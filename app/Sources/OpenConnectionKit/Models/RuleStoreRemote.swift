import Foundation
import PolicyCore
import PolicyWire
import AgentClient

/// Settings and app-only metadata stored in the service's opaque settings object. The service keeps it encrypted and
/// versioned and never reads it. Usage numbers are not stored here (the service counts them) and blocklist entries
/// carry no metadata, which keeps the object far below the 256 KiB limit.
struct SettingsEnvelope: Codable {
    struct CompactRule: Codable, Equatable {
        var created: Date
        var modified: Date
        var approved: Bool
    }
    var schema = 1
    var settings: AppSettings
    var groups: [String: GroupMetadata]
    var rules: [String: CompactRule]
}

extension RuleStore {
    // MARK: operations

    /// Queues operations for the service. Local mode ignores them.
    func emit(_ operations: [ConfigurationOperation]) {
        guard isRemote, !applyingRemote, !operations.isEmpty else { return }
        pendingOps.append(contentsOf: operations)
        Task { await flushOperations() }
    }
    func requireCompleteForReplacement() throws {
        if isRemote && !partialBlocklists.isEmpty {
            throw StoreError.invalid("The service sent only part of its blocklists, so the whole configuration cannot be replaced from here.")
        }
    }

    /// Sends queued operations in order, at most 5,000 per change. A conflict or rejection drops what is queued, reloads the
    /// service's state and reports it, so the screen never keeps changes the service does not have.
    public func flushRemote() async {
        await flushOperations()
        await profileTask?.value
    }
    func flushOperations() async {
        while flushing { await withCheckedContinuation { flushWaiters.append($0) } }
        guard let backend, !pendingOps.isEmpty else { return }
        flushing = true
        defer { flushing = false }
        while !pendingOps.isEmpty {
            let batch = Array(pendingOps.prefix(5_000))
            pendingOps.removeFirst(batch.count)
            do {
                let result = try await backend.apply(ConfigurationChange(expectedRevision: knownRevision, operations: batch))
                knownRevision = result.revision
                remoteEffectiveMode = result.effectiveMode
                applyingRemote = true
                activeProfileID = result.activeProfileID
                applyingRemote = false
                syncMessage = nil
                lastChangeFailed = false
            } catch {
                lastChangeFailed = true
                pendingOps = []
                syncMessage = Self.describeSync(error)
                await reloadConfiguration()
                return
            }
        }
    }
    static func describeSync(_ error: any Error) -> String {
        if case AgentClientError.service(let reply) = error { return ServiceText.describe(reply) }
        return "The service could not be reached: \(error)"
    }

    // MARK: attach / detach

    /// Switches to service mode: the service's rules, groups, profiles and settings replace the local ones until `detach()`.
    public func attach(_ backend: any ConfigurationBackend) async {
        guard !isRemote || serviceAway else { return }
        // After a drop the screen holds the service's copy, so the local copy to return to is the one taken at the first attach.
        let backup = serviceAway ? (localBackup ?? snapshot()) : snapshot()
        do {
            let snap: ConfigurationSnapshot
            do { snap = try await backend.snapshot(includeBlocklistRules: true) } catch AgentClientError.oversizedReply {
                snap = try await backend.snapshot(includeBlocklistRules: false)
            }
            let settings = try await backend.settingsSnapshot()
            localBackup = backup
            self.backend = backend
            isRemote = true
            serviceAway = false
            applyConfiguration(snap)
            applySettings(settings)
            syncMessage = nil
            await refreshStatus()
            await startPush()
            if settingsEnvelopeUnreadable { syncMessage = Self.unreadableSettingsMessage }
            // Seed the service only when it holds no settings at all. Settings it holds but this build cannot read stay untouched.
            if Self.isEmptySettings(settings.data) { scheduleSettingsPush() }
        } catch {
            if serviceAway { detach() }
            syncMessage = "Could not read the service configuration: \(error). Using the local configuration."
        }
    }
    /// The service connection dropped and the app is reconnecting. The service's last snapshot stays on screen and edits are
    /// refused (`guardEditing`), so nothing made now is lost to the reconnect. `attach` ends this; `detach` leaves it for local mode.
    public func suspendRemote() {
        guard isRemote, !serviceAway else { return }
        serviceAway = true
        settingsPushTask?.cancel()
        settingsPushTask = nil
        backend?.setChangeHandler(nil)
        pendingOps = []
        pushActive = false
        lastPushSequence = nil
        syncMessage = Self.serviceAwayMessage
    }
    public func detach() {
        guard isRemote else { return }
        settingsPushTask?.cancel()
        settingsPushTask = nil
        settingsEnvelopeUnreadable = false
        let old = backend
        Task { _ = try? await old?.unsubscribeFromChanges() }
        old?.setChangeHandler(nil)
        backend = nil
        isRemote = false
        serviceAway = false
        pendingOps = []
        remoteEffectiveMode = nil
        partialBlocklists = [:]
        pushActive = false
        lastPushSequence = nil
        activeProfileState = nil
        networkStatus = nil
        filterVerification = nil
        trafficStatus = nil
        subscriptions = []
        if let state = localBackup {
            policy = state.configuration.policy
            profiles = state.configuration.profiles
            ruleMetadata = state.ruleMetadata
            groupMetadata = state.groupMetadata
            settings = state.settings
            applyingRemote = true
            activeProfileID = state.activeProfileID
            applyingRemote = false
        }
        localBackup = nil
        syncMessage = nil
    }

    func applyConfiguration(_ snap: ConfigurationSnapshot) {
        applyingRemote = true
        defer { applyingRemote = false }
        policy = snap.configuration.policy
        profiles = snap.configuration.profiles
        knownRevision = snap.revision
        knownSettingsRevision = max(knownSettingsRevision, 0)
        remoteEffectiveMode = snap.effectiveMode
        activeProfileID = snap.activeProfileID
        partialBlocklists = snap.omittedRuleCounts.filter { $0.value > 0 }
        let known = Set(policy.rules.map(\.id))
        ruleMetadata = ruleMetadata.filter { known.contains($0.key) }
        let groupIDs = Set(groups.map(\.id))
        groupMetadata = groupMetadata.filter { groupIDs.contains($0.key) }
        for g in groups where groupMetadata[g.id] == nil {
            groupMetadata[g.id] = GroupMetadata(name: g.name ?? g.id, details: g.descriptionText ?? "", kind: g.isBlocklist ? .subscribed : .local)
        }
        for id in unapprovedWhenSeen where known.contains(id) {
            var m = ruleMetadata[id] ?? RuleMetadata(createdAt: now)
            m.approved = false
            ruleMetadata[id] = m
            unapprovedWhenSeen.remove(id)
        }
    }
    static func decodeEnvelope(_ data: Data) throws -> SettingsEnvelope {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(SettingsEnvelope.self, from: data)
    }
    static let unreadableSettingsMessage =
        "The service holds settings this version of OpenConnection cannot read, so they were left as they are. "
        + "Settings changed here are not sent to the service."
    /// The service has never stored settings (an empty object, or nothing).
    static func isEmptySettings(_ data: Data) -> Bool { data.isEmpty || data == Data("{}".utf8) }
    func applySettings(_ snap: SettingsSnapshot) {
        knownSettingsRevision = snap.revision
        if Self.isEmptySettings(snap.data) {
            settingsEnvelopeUnreadable = false
            return
        }
        guard let envelope = try? Self.decodeEnvelope(snap.data) else {
            // Written by another version. Pushing the local copy would replace it, so settings stay local until detach.
            settingsEnvelopeUnreadable = true
            syncMessage = Self.unreadableSettingsMessage
            return
        }
        settingsEnvelopeUnreadable = false
        applyingRemote = true
        defer { applyingRemote = false }
        settings = envelope.settings
        for (id, meta) in envelope.groups where groups.contains(where: { $0.id == id }) { groupMetadata[id] = meta }
        for (id, meta) in envelope.rules where rule(id) != nil {
            var m = ruleMetadata[id] ?? RuleMetadata(createdAt: meta.created)
            m.createdAt = meta.created
            m.modifiedAt = meta.modified
            m.approved = meta.approved
            ruleMetadata[id] = m
        }
    }
    func reloadConfiguration() async {
        guard let backend else { return }
        do {
            let snap: ConfigurationSnapshot
            do { snap = try await backend.snapshot(includeBlocklistRules: partialBlocklists.isEmpty) } catch AgentClientError.oversizedReply {
                snap = try await backend.snapshot(includeBlocklistRules: false)
            }
            applyConfiguration(snap)
        } catch { syncMessage = "Could not reload the service configuration: \(error)" }
    }

    // MARK: active profile, status, push

    /// Sends the profile choice through `setActiveProfile`. A refusal puts the service's profile back and says why.
    func requestRemoteActiveProfile(_ id: String?) {
        profileRequestID += 1
        let ticket = profileRequestID
        profileTask = Task {
            await flushOperations()
            guard let backend, ticket == profileRequestID else { return }
            do {
                let state = try await backend.setActiveProfile(id)
                guard ticket == profileRequestID else { return }
                activeProfileState = state
                syncMessage = nil
                await reloadConfiguration()  // the profile's operation mode is part of the effective mode
            } catch {
                guard ticket == profileRequestID else { return }
                syncMessage = Self.describeSync(error)
                if let state = try? await backend.activeProfile() {
                    activeProfileState = state
                    applyingRemote = true
                    activeProfileID = state.profileID
                    applyingRemote = false
                }
            }
        }
    }
    /// Reads the service's status endpoints. A missing one only leaves its part empty.
    public func refreshStatus() async {
        guard let backend else { return }
        if let s = try? await backend.activeProfile() {
            activeProfileState = s
            applyingRemote = true
            activeProfileID = s.profileID
            applyingRemote = false
        }
        networkStatus = try? await backend.networkStatus()
        filterVerification = try? await backend.filterVerification()
        trafficStatus = try? await backend.trafficStatus()
        subscriptions = (try? await backend.subscriptions()) ?? subscriptions
        codeRequirements = (try? await backend.codeRequirements()) ?? codeRequirements
    }
    public func refreshSubscriptions() async {
        guard let backend else { return }
        do { subscriptions = try await backend.subscriptions() } catch { syncMessage = Self.describeSync(error) }
    }
    // MARK: code requirements, re-encryption and logging (service)

    public func refreshCodeRequirements() async {
        guard let backend else { return }
        do { codeRequirements = try await backend.codeRequirements() } catch { syncMessage = Self.describeSync(error) }
    }
    public func removeCodeRequirement(key: String) async {
        guard let backend else { return }
        do {
            codeRequirements = try await backend.removeCodeRequirement(key: key)
            syncMessage = nil
        } catch { syncMessage = Self.describeSync(error) }
    }
    public func refreshLogCategories() async {
        guard let backend else { return }
        do {
            logCategories = try await backend.logCategories()
            syncMessage = nil
        } catch { syncMessage = Self.describeSync(error) }
    }
    public func setLogCategory(_ name: String, level: LogLevel) async {
        guard let backend else { return }
        do {
            logCategories = try await backend.setLogCategory(name: name, level: level)
            syncMessage = nil
        } catch { syncMessage = Self.describeSync(error) }
    }
    /// Rewrites the service's encrypted files under a new key identifier. Administrator only. Queued edits go first.
    @discardableResult public func recryptConfiguration(newKeyIdentifier: String) async -> RecryptResult? {
        guard let backend else {
            syncMessage = "Connect the policy service first."
            return nil
        }
        await flushRemote()
        do {
            let r = try await backend.recryptConfiguration(expectedRevision: knownRevision, newKeyIdentifier: newKeyIdentifier)
            knownRevision = r.revision
            knownSettingsRevision = r.settingsRevision
            lastRecrypt = r
            syncMessage = nil
            return r
        } catch {
            syncMessage = Self.describeSync(error)
            await reloadConfiguration()
            return nil
        }
    }

    /// Deletes the service's recorded history of every user (the rule usage stays unless `includeRuleUsage`). A writer's call; a
    /// refusal is shown in `syncMessage`. Returns what went away, or nil.
    @discardableResult public func eraseHistory(includeRuleUsage: Bool = false) async -> EraseHistoryResult? {
        guard let backend else {
            syncMessage = "Connect the policy service first."
            return nil
        }
        do {
            let result = try await backend.eraseHistory(includeRuleUsage: includeRuleUsage)
            syncMessage = nil
            return result
        } catch {
            syncMessage = Self.describeSync(error)
            return nil
        }
    }

    /// Subscribes to pushed hints. Polling continues at a lower rate, because hints can be lost.
    func startPush() async {
        guard let backend else { return }
        backend.setChangeHandler { [weak self] note in Task { @MainActor in await self?.handleChange(note) } }
        do {
            let first = try await backend.subscribeToChanges()
            lastPushSequence = first.sequence
            pushActive = true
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
        if kinds.contains(.configuration) || kinds.contains(.activeProfile), pendingOps.isEmpty, !flushing { await reloadConfiguration() }
        if kinds.contains(.configuration) || kinds.contains(.activeProfile) { scheduleRevisionCheck() }
        if kinds.contains(.settings), settingsPushTask == nil, !settingsPushInFlight, let snap = try? await backend.settingsSnapshot(),
            snap.revision != knownSettingsRevision
        {
            applySettings(snap)
        }
        if kinds.contains(.activeProfile), let s = try? await backend.activeProfile() {
            activeProfileState = s
            applyingRemote = true
            activeProfileID = s.profileID
            applyingRemote = false
        }
        if kinds.contains(.subscriptions) { subscriptions = (try? await backend.subscriptions()) ?? subscriptions }
        if kinds.contains(.network) { networkStatus = try? await backend.networkStatus() }
        if kinds.contains(.filterVerification) { filterVerification = try? await backend.filterVerification() }
        if kinds.contains(.prompts) { onPromptsChanged?() }
    }

    /// A hint can be delivered just before the service has finished saving. One cheap check shortly afterwards catches that.
    func scheduleRevisionCheck() {
        Task { [weak self, clock] in
            try? await clock.sleep(for: 0.3)
            guard let self, let backend = self.backend, self.pendingOps.isEmpty, !self.flushing else { return }
            if let revs = try? await backend.revisions(), revs.revision != self.knownRevision { await self.reloadConfiguration() }
        }
    }

    // MARK: polling

    /// Called every couple of seconds while connected. Reloads when the service's revisions moved and refreshes usage now and then.
    public func poll() async {
        guard let backend, !flushing, pendingOps.isEmpty, !settingsPushInFlight else { return }
        pollCounter += 1
        // With push working, polling is only a safety net.
        if pushActive, pollCounter % 6 != 0 { return }
        do {
            let revs = try await backend.revisions()
            if revs.revision != knownRevision { await reloadConfiguration() }
            if revs.settingsRevision != knownSettingsRevision, settingsPushTask == nil { applySettings(try await backend.settingsSnapshot()) }
            if pollCounter % 3 == 1 || pushActive {
                applyUsage(try await backend.ruleUsage())
                await refreshStatus()
            }
        } catch { syncMessage = "Lost contact with the service: \(error)" }
    }
    /// Service-counted usage replaces the local counters, so "last used" reflects real decisions.
    public func applyUsage(_ entries: [RuleUsageEntry]) {
        let known = Set(policy.rules.map(\.id))
        for e in entries where known.contains(e.ruleID) {
            var m = ruleMetadata[e.ruleID] ?? RuleMetadata(createdAt: .distantPast)
            m.lastUsedAt = e.lastMatch > 0 ? Date(timeIntervalSince1970: TimeInterval(e.lastMatch)) : nil
            m.useCount = Int(min(e.matchCount, UInt64(Int.max)))
            ruleMetadata[e.ruleID] = m
        }
    }

    // MARK: settings

    func scheduleSettingsPush() {
        guard !settingsEnvelopeUnreadable else { return }
        settingsPushTask?.cancel()
        settingsPushTask = Task { [weak self, clock] in
            try? await clock.sleep(for: 0.4)
            guard !Task.isCancelled else { return }
            await self?.performSettingsPush()
        }
    }
    /// Sends settings and metadata to the service now, replacing any scheduled push. On a revision conflict the service's copy wins.
    public func pushSettingsNow() async {
        settingsPushTask?.cancel()
        settingsPushTask = nil
        await performSettingsPush()
    }
    /// The push itself. It must not cancel `settingsPushTask`: the scheduled push runs inside that task, and cancelling it
    /// made the service call fail with CancellationError ("Settings were not saved").
    private func performSettingsPush() async {
        guard let backend, !settingsEnvelopeUnreadable else { return }
        while settingsPushInFlight { await withCheckedContinuation { settingsPushWaiters.append($0) } }
        settingsPushInFlight = true
        defer { settingsPushInFlight = false }
        var compact: [String: SettingsEnvelope.CompactRule] = [:]
        let blockIDs = Set(blocklists.map(\.id))
        let blockRules = Set(policy.rules.filter { $0.groupID.map(blockIDs.contains) ?? false }.map(\.id))
        for (id, m) in ruleMetadata where !blockRules.contains(id) { compact[id] = .init(created: m.createdAt, modified: m.modifiedAt, approved: m.approved) }
        let envelope = SettingsEnvelope(settings: settings, groups: groupMetadata, rules: compact)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try encoder.encode(envelope)
            let revs = try await backend.pushSettings(SettingsChange(expectedRevision: knownSettingsRevision, data: data))
            knownSettingsRevision = revs.settingsRevision
            if revs.revision != knownRevision && pendingOps.isEmpty && !flushing { knownRevision = revs.revision }
        } catch {
            if case AgentClientError.service(.revisionConflict(_)) = error {
                syncMessage = "Settings changed elsewhere; the service's copy was loaded."
                if let snap = try? await backend.settingsSnapshot() { applySettings(snap) }
            } else if error is CancellationError {
                // Superseded by a newer push; that one reports its own result.
            } else {
                syncMessage = "Settings were not saved: \(Self.describeSync(error))"
            }
        }
    }
}
