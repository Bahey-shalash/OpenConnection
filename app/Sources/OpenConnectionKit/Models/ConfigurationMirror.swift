import AgentClient
import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// The link between the repository and the policy service. In local mode it does nothing. Attached, the service's rules, groups,
/// profiles and settings replace the local ones; edits go out as operations, and what the service reports comes back in.
@MainActor @Observable public final class ConfigurationMirror: ConfigurationLink {
    /// Where the configuration lives. `away` keeps the service's last snapshot on screen, read-only, while the connection is re-established.
    enum State {
        case local
        case remote(any ConfigurationBackend)
        case away(any ConfigurationBackend)
    }
    private(set) var state = State.local
    /// Mode in force according to the service (the active profile's mode), nil in local mode.
    private(set) var remoteEffectiveMode: OperationMode?
    /// The profile that was active when the service named that mode. Another one brings its own, and the rules' revision does not move for it.
    @ObservationIgnored private var profileOfMode: String?
    public private(set) var pushActive = false
    /// The last batch sent to the service was refused. Cleared by the next accepted batch.
    public internal(set) var lastChangeFailed = false
    /// Latest sync problem or notice from the service. Cleared by the next successful exchange.
    public internal(set) var syncMessage: String?
    /// What a question without an answer made the page say, and what stood there before.
    @ObservationIgnored private var lostAnswer: (said: String, before: String?)?
    /// Blocklist group id to the number of entries the service did not send (replies stay below the size limit).
    public internal(set) var partialBlocklists: [String: Int] = [:]
    private(set) var pausedLists: Set<String> = []
    public let status = ServiceStatus()
    /// Whether a window can show how often rules were used. Without one the poll does not ask.
    @ObservationIgnored var showsUsage: () -> Bool = { true }
    /// Set by the host. A change made here was taken by the service (nil), or refused and put back: why, for the person to see where they are.
    @ObservationIgnored var onAnswer: (_ problem: String?) -> Void = { _ in }
    /// Set by the host. Strict was chosen before there was a service, and the one that answers for the first time holds no decision yet.
    @ObservationIgnored var onStrictBeforeService: () -> Void = {}
    /// Whether a window can show the entries of a long blocklist. Without one only the short lists are read.
    @ObservationIgnored var showsLists: () -> Bool = { true }
    /// Set by the host so that a pushed prompt change makes the alert list refresh at once.
    public var onPromptsChanged: (() -> Void)?

    /// The service's rules as last read or changed here. Seen by views whose answer depends on the rules.
    var knownRevision: UInt64 = 0
    /// The edits that wait to be sent, each with its operations. An edit is sent in one piece, so that it happens as a whole or not at all.
    @ObservationIgnored var pendingOps: [PendingEdit] = []
    /// Edits the service did not take. What the app wrote down about them goes back when the service's rules are read again.
    @ObservationIgnored var refusedEdits: [PendingEdit] = []
    @ObservationIgnored var isCleaningUp = false
    @ObservationIgnored let flushing = AsyncTurnstile()
    /// The screen lacks something the service has: edits that were still queued when it was set to the service's state, or what the service
    /// changed in a configuration sent to it. The rules are read again after sending.
    @ObservationIgnored private var readsAgainAfterSending = false
    @ObservationIgnored private var applyingRemote = false
    @ObservationIgnored private var localBackup: PersistedState?
    /// Goes up with every attach and every loss of a connection. An attach that was overtaken stops, or it would leave a dead connection in use.
    @ObservationIgnored private var connectionNumber = 0
    @ObservationIgnored var pollCounter = 0
    @ObservationIgnored private var lastPoll: TimeInterval = 0
    @ObservationIgnored var lastPushSequence: UInt64?
    @ObservationIgnored private var profileRequestID = 0
    @ObservationIgnored private var profileTask: Task<Void, Never>?
    @ObservationIgnored private(set) lazy var settingsSync = ServiceSettingsSync(mirror: self, repository: repository, settings: settings, clock: clock)
    let repository: RuleRepository
    private let settings: SettingsStore
    let clock: any WallClock

    init(repository: RuleRepository, settings: SettingsStore, clock: any WallClock) {
        self.repository = repository
        self.settings = settings
        self.clock = clock
    }

    var backend: (any ConfigurationBackend)? {
        switch state {
        case .local: nil
        case .remote(let backend), .away(let backend): backend
        }
    }
    public var isRemote: Bool { if case .local = state { false } else { true } }
    /// The service connection dropped and is being re-established: the service's last snapshot stays on screen, read-only.
    public var serviceAway: Bool { if case .away = state { true } else { false } }

    // MARK: what the repository asks

    var isApplyingRemote: Bool { applyingRemote }
    /// False while the service holds settings this build cannot read: what is set here is then gone at the next start.
    var savesSettings: Bool { !settingsSync.envelopeUnreadable }
    var effectiveMode: OperationMode? { remoteEffectiveMode }
    var holdsPartialBlocklists: Bool { isRemote && !partialBlocklists.isEmpty }
    func isPartial(blocklist groupID: String) -> Bool { partialBlocklists[groupID] != nil }
    func entriesNotLoaded(in groupID: String) -> Int? { partialBlocklists[groupID] }
    func send(_ operations: [ConfigurationOperation], since before: RuleRepository.Notes?) {
        guard isRemote, !applyingRemote, !operations.isEmpty else { return }
        completeLastEdit(with: before ?? repository.notes)
        // Too many for one change: the rules as they are now say the same in one operation.
        let fits = operations.count <= ConfigurationWire.maximumOperations || holdsPartialBlocklists
        let sent = fits ? operations : [.replaceConfiguration(repository.configuration)]
        pendingOps.append(PendingEdit(operations: sent, before: before, isCleanup: isCleaningUp))
        Task { await flushOperations() }
    }
    /// A change is on its way to the service, or waits for its turn.
    var isSending: Bool { !pendingOps.isEmpty || flushing.busy || settingsSync.task != nil || settingsSync.pushInFlight }
    func modeChanged(to mode: OperationMode) {
        guard isRemote else { return }
        // While a profile is on, its own mode is in force and not this one.
        if repository.activeProfileID == nil { remoteEffectiveMode = mode }
        send([.setOperationMode(mode)], since: nil)
    }
    func activeProfileModeChanged(to mode: OperationMode) { if isRemote { remoteEffectiveMode = mode } }
    func localStateChanged() {
        guard !applyingRemote else { return }
        if isCleaningUp { settingsSync.scheduleQuietly() } else { settingsSync.schedule() }
    }
    /// Writes the service's state into the repository: nothing written here is sent back.
    func applying(_ write: () -> Void) {
        applyingRemote = true
        defer { applyingRemote = false }
        write()
    }

    // MARK: attach / detach

    /// Switches to service mode: the service's rules, groups, profiles and settings replace the local ones until `detach()`.
    public func attach(_ backend: any ConfigurationBackend) async {
        guard !isRemote || serviceAway else { return }
        // After a drop the screen holds the service's copy, so the local copy to return to is the one taken at the first attach.
        let backup = serviceAway ? (localBackup ?? repository.snapshot()) : repository.snapshot()
        connectionNumber += 1
        let mine = connectionNumber
        do {
            let snap = try await read(backend)
            let settings = try await backend.settingsSnapshot()
            guard mine == connectionNumber else { return }
            localBackup = backup
            let isReturning = serviceAway
            let wasStrict = !isReturning && repository.preset == .strict
            state = .remote(backend)
            applyConfiguration(snap)
            if !isReturning {
                // Those of the local file. Any program of the user can write that, and the suggestions say that the person allowed these before.
                repository.expiredTemporary = []
                repository.onReplaced()
            }
            settingsSync.apply(settings)
            syncMessage = nil
            await refreshStatus()
            await readLogCategoriesAgain(from: backend)
            let repairs = (try? await backend.revisions())?.repairs
            guard mine == connectionNumber else { return }
            status.repairs = repairs
            await startPush()
            // A window opened while this was read.
            if showsLists() && !askedForLists { await loadLists() }
            guard mine == connectionNumber else { return }
            if settingsSync.envelopeUnreadable { syncMessage = ServiceSettingsSync.unreadableMessage }
            // Seed the service only when it holds no settings at all, also none saved since we read them. Settings it holds but this build cannot
            // read stay untouched.
            if SettingsEnvelope.isEmpty(settings.data) && settingsSync.knownRevision == settings.revision {
                settingsSync.seed()
                // Any program can write the local file, so only what makes the firewall stricter is taken from it. Balanced is how a service starts.
                if wasStrict, repository.holdsNoRulesYet { onStrictBeforeService() }
            }
        } catch {
            guard mine == connectionNumber else { return }
            if serviceAway { detach() }
            syncMessage = tr("The rules in the background service could not be read, so you see the copy kept by this app. (%@)", errorText(error))
        }
    }
    /// The service connection dropped and the app is reconnecting. The service's last snapshot stays on screen and edits are
    /// refused (`guardEditing`), so nothing made now is lost to the reconnect. `attach` ends this; `detach` leaves it for local mode.
    public func suspendRemote() {
        connectionNumber += 1
        guard case .remote(let backend) = state else { return }
        state = .away(backend)
        settingsSync.suspend()
        backend.setChangeHandler(nil)
        status.forgetVerification()
        completeLastEdit(with: repository.notes)
        refusedEdits += pendingOps
        pendingOps = []
        pushActive = false
        lastPushSequence = nil
        // One that is back at once is no news, and a line that comes and goes would only move the page.
        Task { [weak self, clock] in
            try? await clock.sleep(for: QuickControls.returnTime)
            if self?.serviceAway == true { self?.syncMessage = RuleRepository.serviceAwayMessage }
        }
    }
    public func detach() {
        connectionNumber += 1
        guard isRemote else { return }
        settingsSync.cancelScheduled()
        settingsSync.forgetUnreadable()
        let old = backend
        Task { _ = try? await old?.unsubscribeFromChanges() }
        old?.setChangeHandler(nil)
        state = .local
        pendingOps = []
        refusedEdits = []
        // Nothing is waiting for the service's answer any more.
        lastChangeFailed = false
        remoteEffectiveMode = nil
        partialBlocklists = [:]
        pausedLists = []
        pushActive = false
        lastPushSequence = nil
        status.clearLive()
        if let backup = localBackup {
            repository.policy = backup.configuration.policy
            repository.profiles = backup.configuration.profiles
            repository.ruleMetadata = backup.ruleMetadata
            repository.groupMetadata = backup.groupMetadata
            settings.settings = backup.settings
            applying { repository.activeProfileID = backup.activeProfileID }
        }
        localBackup = nil
        syncMessage = nil
        repository.onReplaced()
    }

    // MARK: lists

    /// A list up to this long is always here. The one the person keeps themselves is, and an entry added to it is found at once.
    static let shortList = 1_000

    /// Whether the last reading asked for the long lists too.
    @ObservationIgnored private var askedForLists = false
    /// The service's rules with the lists that are wanted now, and without the long ones when they are too large to be sent.
    private func read(_ backend: any ConfigurationBackend) async throws -> ConfigurationSnapshot {
        askedForLists = showsLists()
        guard askedForLists else { return try await backend.snapshot(with: .upTo(Self.shortList)) }
        do { return try await backend.snapshot(with: .all) } catch AgentClientError.oversizedReply {
            return try await backend.snapshot(with: .upTo(Self.shortList))
        }
    }
    /// A window opened: the long lists are read again.
    func loadLists() async { if holdsPartialBlocklists { await reloadConfiguration() } }
    /// No window has been open for a while: the entries of the long lists go, and only how many there are stays. Edits that still wait to be sent
    /// carry what they need.
    func letGoOfLists() {
        guard isRemote else { return }
        let lists = Set(repository.blocklists.map(\.id))
        let long = repository.policy.rules.countsByGroup.filter { lists.contains($0.key) && $0.value > Self.shortList }
        guard !long.isEmpty else { return }
        applying {
            repository.policy.rules = repository.policy.rules.rules(outside: Set(long.keys))
            partialBlocklists.merge(long) { $0 + $1 }
        }
    }

    func applyConfiguration(_ snap: ConfigurationSnapshot) {
        applying {
            repository.policy = snap.configuration.policy
            repository.profiles = snap.configuration.profiles
            knownRevision = snap.revision
            (remoteEffectiveMode, profileOfMode) = (snap.effectiveMode, snap.activeProfileID)
            repository.activeProfileID = snap.activeProfileID
            partialBlocklists = snap.omittedRuleCounts.filter { $0.value > 0 }
            pausedLists = Set(snap.pausedLists ?? [])
            takeBackRefusedEdits(revision: snap.revision)
            repository.reconcileMetadata()
        }
    }
    /// `afterRefusal`: the service's state is wanted even though newer edits are queued, because those are sent against it.
    func reloadConfiguration(afterRefusal: Bool = false) async {
        guard let backend else { return }
        let mine = connectionNumber
        do {
            let snap = try await read(backend)
            // Disconnected meanwhile: the app's own rules are back, and those of the service do not belong over them.
            guard mine == connectionNumber else { return }
            forgetLostAnswer()
            // Two reloads can overlap and their answers change places. The service only counts up, so the older answer is dropped.
            guard snap.revision >= knownRevision else { return }
            // An edit made while we waited is not in this answer, and applying it would take the edit off the screen. Sending the edit
            // settles things: it is refused and everything read again if the service moved, and otherwise there was nothing new here.
            guard afterRefusal || pendingOps.isEmpty && !flushing.busy else { return }
            applyConfiguration(snap)
        } catch {
            guard mine == connectionNumber else { return }
            noteLostAnswer(tr("The rules in the background service could not be read again. (%@)", errorText(error)))
        }
    }
    /// The service saved our settings and reported its revisions. Settings do not move the rules' revision, so another one means that the rules
    /// were changed elsewhere: read them. Our own change in flight sorts itself out when the service answers it.
    func settingsWereWritten(serviceRevision: UInt64) async {
        if serviceRevision != knownRevision && pendingOps.isEmpty && !flushing.busy { await reloadConfiguration() }
    }

    // MARK: active profile

    /// The service named its active profile. Reads the mode again when that belongs to another one.
    func profileWasNamed(_ profile: ActiveProfileState) async {
        if isRemote, profile.profileID != profileOfMode { await reloadConfiguration() }
    }
    /// Nothing chosen until now is sent any more.
    func withdrawProfileRequest() { profileRequestID += 1 }
    /// Sends the profile choice through `setActiveProfile`. A refusal puts the service's profile back and says why.
    func requestActiveProfile(_ id: String?) {
        profileRequestID += 1
        let ticket = profileRequestID
        profileTask = Task {
            await flushOperations()
            guard let backend, ticket == profileRequestID else { return }
            do {
                let state = try await backend.setActiveProfile(id)
                guard ticket == profileRequestID, isRemote else { return }
                status.activeProfileState = state
                syncMessage = nil
                await reloadConfiguration()  // the profile's operation mode is part of the effective mode
            } catch {
                guard ticket == profileRequestID, isRemote else { return }
                syncMessage = errorText(error)
                onAnswer(tr("The change was not saved: %@", errorText(error)))
                if let state = try? await backend.activeProfile(), isRemote {
                    status.activeProfileState = state
                    applying { repository.activeProfileID = state.profileID }
                }
            }
        }
    }

    // MARK: operations

    /// Sends queued edits in order, several short ones in one change and never a part of one. A conflict or rejection drops what is queued, reloads the
    /// service's state and reports it, so the screen never keeps changes the service does not have.
    public func flushRemote() async {
        await flushOperations()
        await profileTask?.value
    }
    func flushOperations() async {
        completeLastEdit(with: repository.notes)
        await flushing.waitForTurn()
        guard let backend, !pendingOps.isEmpty else { return }
        flushing.enter()
        defer { flushing.leave() }
        while !pendingOps.isEmpty {
            var batch = [pendingOps.removeFirst()]
            var operations = batch[0].operations
            while let next = pendingOps.first, !next.isCleanup, !batch[0].isCleanup, operations.count + next.operations.count <= 5_000 {
                operations += next.operations
                batch.append(pendingOps.removeFirst())
            }
            do {
                let result = try await backend.apply(ConfigurationChange(expectedRevision: knownRevision, operations: operations))
                guard isRemote else { return }
                knownRevision = result.revision
                // The service may save another configuration than the one it was given: it ends rules of an earlier login.
                if operations.contains(where: { if case .replaceConfiguration = $0 { true } else { false } }) { readsAgainAfterSending = true }
                (remoteEffectiveMode, profileOfMode) = (result.effectiveMode, result.activeProfileID)
                applying { repository.activeProfileID = result.activeProfileID }
                syncMessage = nil
                lastChangeFailed = false
                onAnswer(nil)
            } catch {
                guard isRemote else { return }
                lastChangeFailed = true
                dropEdits(batch, after: error)
                if batch[0].isCleanup {
                    readsAgainAfterSending = true
                    continue
                }
                syncMessage = errorText(error)
                onAnswer(tr("The change was not saved: %@", errorText(error)))
                await readWhileSending()
                return
            }
        }
        if readsAgainAfterSending { await readWhileSending() }
    }
    private func readWhileSending() async {
        await reloadConfiguration(afterRefusal: true)
        readsAgainAfterSending = !pendingOps.isEmpty
    }

    // MARK: push

    /// Subscribes to pushed hints. Polling continues at a lower rate, because hints can be lost.
    private func startPush() async {
        guard let backend else { return }
        backend.setChangeHandler { [weak self] note in Task { @MainActor in await self?.handleChange(note) } }
        do {
            let first = try await backend.subscribeToChanges()
            guard isRemote else { return }
            lastPushSequence = first.sequence
            pushActive = true
            // Nothing is pushed for a change made after our read and before this subscription; the reply's revision shows it.
            guard let current = first.state else { return }
            if current.revisions.revision != knownRevision || current.activeProfileID != status.activeProfileState?.profileID {
                if let chosen = try? await backend.activeProfile() { status.activeProfileState = chosen }
                await reloadConfiguration()
            }
            if current.revisions.settingsRevision > settingsSync.knownRevision { await settingsSync.readIfMoved() }
        } catch {
            pushActive = false
            backend.setChangeHandler(nil)
        }
    }
    /// A pushed change hint: re-read only what the kinds name. A gap in the sequence means a hint was lost, so everything is re-read.
    public func handleChange(_ note: ChangeNotification) async {
        guard let backend, isRemote else { return }
        let gap = lastPushSequence.map { note.sequence > $0 + 1 } ?? false
        lastPushSequence = note.sequence
        let kinds = gap ? Set(ChangeKind.allCases) : Set(note.kinds)
        if kinds.contains(.configuration) || kinds.contains(.activeProfile), pendingOps.isEmpty, !flushing.busy { await reloadConfiguration() }
        if kinds.contains(.configuration) || kinds.contains(.activeProfile) { scheduleRevisionCheck() }
        if kinds.contains(.activeProfile), let s = try? await backend.activeProfile(), isRemote {
            status.activeProfileState = s
            applying { repository.activeProfileID = s.profileID }
        }
        if kinds.contains(.subscriptions) {
            status.subscriptions = (try? await backend.subscriptions()) ?? status.subscriptions
            status.unreadableSubscriptionStore = (try? await backend.subscriptionStoreStatus())?.unreadableCopy
        }
        if kinds.contains(.network) { status.networkStatus = (try? await backend.networkStatus()) ?? status.networkStatus }
        if kinds.contains(.filterVerification) { status.take(verification: try? await backend.filterVerification()) }
        if kinds.contains(.prompts) { onPromptsChanged?() }
        // Last, because it may wait for a save of ours and the rest, a question above all, must not.
        if kinds.contains(.settings) { await settingsSync.readIfMoved() }
    }
    /// A hint can be delivered just before the service has finished saving. One cheap check shortly afterwards catches that.
    private func scheduleRevisionCheck() {
        Task { [weak self, clock] in
            try? await clock.sleep(for: 0.3)
            // A hint can overtake the answer to our own change, and `handleChange` leaves it then. So the check waits for that answer
            // instead of giving up. Changes still queued will be refused and reload if anything moved, so they need no check.
            await self?.flushing.waitForTurn()
            guard let self, let backend = self.backend, self.pendingOps.isEmpty, !self.flushing.busy else { return }
            guard let revs = try? await backend.revisions() else { return }
            self.status.repairs = revs.repairs
            if revs.revision != self.knownRevision { await self.reloadConfiguration() }
            if let profile = self.status.activeProfileState { await self.profileWasNamed(profile) }
        }
    }

    /// A window opened after a time without one: its pages show how often rules were used.
    func readUsage() async { if let usage = try? await backend?.ruleUsage() { repository.applyUsage(usage) } }

    // MARK: polling

    private static let pushedPollInterval: TimeInterval = 12
    /// Called every couple of seconds while connected. Reloads when the service's revisions moved and refreshes usage now and then.
    public func poll() async {
        guard let backend, !flushing.busy, pendingOps.isEmpty, !settingsSync.pushInFlight else { return }
        pollCounter += 1
        // With push working, polling is only a safety net: every sixth of the quick polls, or each of the slow ones.
        let now = clock.uptime()
        if pushActive, pollCounter % 6 != 0, now - lastPoll < Self.pushedPollInterval { return }
        lastPoll = now
        do {
            let revs = try await backend.revisions()
            guard isRemote else { return }
            status.repairs = revs.repairs
            if revs.revision != knownRevision || !refusedEdits.isEmpty { await reloadConfiguration() } else { forgetLostAnswer() }
            if revs.settingsRevision != settingsSync.knownRevision { await settingsSync.readIfMoved() }
            settingsSync.sendWaitingNotes()
            if pollCounter % 3 == 1 || pushActive {
                if showsUsage() { repository.applyUsage(try await backend.ruleUsage()) }
                await refreshStatus()
            }
        } catch { if isRemote { noteLostAnswer(errorText(error)) } }
    }
    private func noteLostAnswer(_ problem: String) {
        lostAnswer = (problem, syncMessage == lostAnswer?.said ? lostAnswer?.before : syncMessage)
        syncMessage = problem
    }
    /// The service answers again. What the page said before, such as a change that was refused, still holds.
    private func forgetLostAnswer() {
        if let lostAnswer, syncMessage == lostAnswer.said { syncMessage = lostAnswer.before }
        lostAnswer = nil
    }
}
