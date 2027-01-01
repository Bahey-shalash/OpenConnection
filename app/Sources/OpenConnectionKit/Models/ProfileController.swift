import Clocks
import Foundation
import Observation
import PolicyCore

public enum ProfileError: Error, CustomStringConvertible, Equatable, Sendable {
    case emptyName, duplicateName, switchingNotAllowed, unknown
    public var description: String {
        switch self {
        case .emptyName: tr("Enter a profile name.")
        case .duplicateName: tr("A profile with that name already exists.")
        case .switchingNotAllowed: tr("Profile switching is turned off in Security settings.")
        case .unknown: tr("That profile no longer exists.")
        }
    }
}

@MainActor @Observable public final class ProfileController {
    public let store: RuleStore

    public init(store: RuleStore) { self.store = store }
    public var profiles: [Profile] { store.profiles }
    public var active: Profile? { store.activeProfileID.flatMap { id in store.profiles.first { $0.id == id } } }

    public func create(name: String, mode: OperationMode = .interactive, networks: [NetworkMatch] = []) throws -> Profile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProfileError.emptyName }
        guard !store.profiles.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else { throw ProfileError.duplicateName }
        let profile = Profile(id: UUID().uuidString, name: trimmed, mode: mode, priority: 0, networks: networks)
        try store.addProfile(profile)
        return profile
    }
    /// What to say beside the name field while the person types; nil when the name can be saved.
    func nameProblem(_ name: String, for id: String) -> ProfileError? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .emptyName }
        return store.profiles.contains { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame } ? .duplicateName : nil
    }
    /// Rules dropped on a profile apply only while it is on; dropped on "Always" (nil) they apply whatever is on. Entries of blocklists
    /// stay as they are. Returns how many rules changed.
    @discardableResult func move(rules ids: [String], to profileID: String?) throws -> Int {
        if let profileID, !store.profiles.contains(where: { $0.id == profileID }) { throw ProfileError.unknown }
        let repository = store.repository
        let lists = Set(repository.blocklists.map(\.id))
        var changed = 0
        for id in ids {
            guard var rule = repository.rule(id), rule.profileID != profileID, !(rule.groupID.map(lists.contains) ?? false) else { continue }
            rule.profileID = profileID
            try repository.update(rule)
            changed += 1
        }
        return changed
    }
    public func rename(_ id: String, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProfileError.emptyName }
        guard var p = store.profiles.first(where: { $0.id == id }) else { throw ProfileError.unknown }
        guard !store.profiles.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw ProfileError.duplicateName
        }
        p.name = trimmed
        try store.updateProfile(p)
    }
    public func setMode(_ mode: OperationMode, for id: String) throws {
        guard var p = store.profiles.first(where: { $0.id == id }) else { throw ProfileError.unknown }
        p.mode = mode
        try store.updateProfile(p)
        if store.activeProfileID == id && !store.isRemote { store.mode = mode }
    }
    /// What happens to a new app from now on. While a profile is on it is the profile's to say, so the choice belongs to the profile.
    func setModeInForce(_ mode: OperationMode) throws {
        try store.repository.guardService()
        if let active { try setMode(mode, for: active.id) } else { store.mode = mode }
    }
    /// `current` is the network this Mac is in when the person links it from there: an older entry of the profile that may mean it
    /// (`NetworkMatch.mayMean`) goes, because the new one completes it.
    public func addNetwork(_ match: NetworkMatch, to id: String, confirming current: NetworkContext? = nil) throws {
        guard var p = store.profiles.first(where: { $0.id == id }) else { throw ProfileError.unknown }
        if let current { p.networks.removeAll { $0.mayMean(current) } }
        if !p.networks.contains(match) { p.networks.append(match) }
        try store.updateProfile(p)
    }
    public func removeNetwork(at index: Int, from id: String) throws {
        guard var p = store.profiles.first(where: { $0.id == id }), p.networks.indices.contains(index) else { throw ProfileError.unknown }
        p.networks.remove(at: index)
        try store.updateProfile(p)
    }
    /// nil deactivates. The profile's operation mode takes effect while it is active.
    public func activate(_ id: String?) throws {
        guard store.settings.security.allowProfileSwitching else { throw ProfileError.switchingNotAllowed }
        // The service switches. While it is away the page would name a profile that is not on.
        try store.repository.guardService()
        if let id {
            guard let p = store.profiles.first(where: { $0.id == id }) else { throw ProfileError.unknown }
            store.activeProfileID = id
            if !store.isRemote { store.mode = p.mode }  // the service applies the profile's mode itself
        } else {
            store.activeProfileID = nil
        }
    }
}

/// Reports every component as not installed. Used until the user presses an install button, so no real controller exists before then.
@MainActor final class NotYetRequestedActivator: SystemExtensionActivating {
    func state(of component: ActivationComponent) -> ActivationState { .notInstalled }
    func activate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
    func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
    func activeProfileDidChange(_ id: String?) {}
    func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { tr("Nothing to uninstall.") }
}

@MainActor @Observable public final class ActivationModel {
    public private(set) var states: [ActivationComponent: ActivationState] = [:] {
        didSet {
            if state(.dnsProxy).isActive, oldValue[.dnsProxy]?.isActive != true { onDNSProxyActive?() }
            let isAdded = state(.policyDaemon).isActive && oldValue[.policyDaemon] == .notInstalled
            let isAllowed = state(.filterExtension).isActive && oldValue[.filterExtension] == .awaitingUserApproval
            if hasLooked, isAdded || isAllowed { onSetUp?() }
        }
    }
    /// The background service was just added, or the filter allowed. It takes a moment until they answer.
    @ObservationIgnored var onSetUp: (() -> Void)?
    /// The graph's clock.
    @ObservationIgnored var clock: any WallClock = SystemClock()
    /// macOS was asked what is installed. Before that `states` says nothing.
    private var hasLooked = false
    /// The background service is on this Mac, or nobody has looked yet.
    var mayHaveService: Bool { !hasLooked || state(.policyDaemon) != .notInstalled }
    /// False once macOS says that this Mac has no background service, or that the filter waits to be allowed. A running filter without its
    /// service is no missing setup but a fault, except while the parts are being turned on one after the other.
    var isSetUp: Bool {
        guard state(.filterExtension) != .awaitingUserApproval else { return false }
        return mayHaveService || state(.filterExtension).isActive && busy.isEmpty
    }
    /// The DNS proxy was turned on, or found to be on. It takes a moment until it runs and says with which settings.
    @ObservationIgnored var onDNSProxyActive: (() -> Void)?
    /// Hears why a part could not be turned off.
    @ObservationIgnored var onRefusal: ((String) -> Void)?
    /// Returns once a part that was just turned on or started again answers, or after a while without it.
    @ObservationIgnored var waitForAnswer: ((ActivationComponent) async -> Void)?
    public private(set) var busy: Set<ActivationComponent> = []
    private var settling: Set<ActivationComponent> = []
    public private(set) var log: [String] = []
    /// Whether macOS opens the app at login. The menu bar item and the alerts then come back after a restart.
    public private(set) var loginStart = LoginStart.unavailable
    /// Why the last change of `loginStart` did not work, or nil.
    public private(set) var loginStartProblem: String?
    /// Whether the DNS proxy runs with the DNS settings as they are now. It follows what the proxy reports, so it is asked each time.
    public var dnsSettingsAreApplied: Bool { activator.dnsSettingsAreApplied }
    private var activator: any SystemExtensionActivating
    private var factory: (@MainActor () -> any SystemExtensionActivating)?
    /// `factory` builds the real controller. It runs once, on the first activate or remove request, never at launch.
    public init(activator: any SystemExtensionActivating, factory: (@MainActor () -> any SystemExtensionActivating)? = nil) {
        self.activator = factory == nil ? activator : NotYetRequestedActivator()
        self.factory = factory
        refresh()
    }
    public var hasDeferredController: Bool { factory != nil }
    func setFactory(_ f: @escaping @MainActor () -> any SystemExtensionActivating) {
        factory = f
        activator = NotYetRequestedActivator()
        refresh()
    }
    public func refresh() {
        for c in ActivationComponent.allCases { states[c] = activator.state(of: c) }
        loginStart = activator.loginStart
    }
    /// Opens the app at login from now on, or no longer. What is shown afterwards is what macOS reports.
    public func setOpensAtLogin(_ opens: Bool) async {
        loginStartProblem = nil
        let real = realActivator()
        do { try await real.setOpensAtLogin(opens) } catch { loginStartProblem = errorText(error) }
        loginStart = real.loginStart
    }
    public private(set) var refreshing = false
    /// Asks the system what is installed (after a relaunch nothing is remembered) and shows it. Reading installs nothing, so the
    /// deployment controller is created for this when it does not exist yet. Components with a request in flight keep their state.
    /// Not during an uninstall, which reads the state itself at its end: a look can also bring an older part up to date.
    public func refreshFromSystem() async {
        guard !refreshing, !uninstalling else { return }
        refreshing = true
        defer { refreshing = false }
        let source = realActivator()
        await source.refreshState()
        readStates()
        hasLooked = true
    }
    /// macOS tells nothing of what the person allows in System Settings, and they need not come back to this app for it to happen. While a page
    /// that says so is open, look every few seconds as long as something waits. Ends with the page's task.
    func noticeApproval() async {
        while (try? await clock.sleep(for: 2)) != nil {
            if ActivationComponent.allCases.contains(where: { state($0) == .awaitingUserApproval }) { await refreshFromSystem() }
        }
    }
    /// Forwarded only once the real controller exists, so a profile switch never creates it.
    public func activeProfileDidChange(_ id: String?) { if factory == nil { activator.activeProfileDidChange(id) } }
    /// Forwarded like a profile switch: only the real controller knows a proxy to tell. Returns whether one is to run with the settings now.
    func applyDNSSettings() async -> Bool {
        guard factory == nil else { return false }
        defer { readStates() }
        return await activator.applyDNSSettings()
    }
    public func state(_ c: ActivationComponent) -> ActivationState { states[c] ?? .notInstalled }
    public var canRunFilter: Bool { ActivationComponent.allCases.allSatisfy { state($0).isActive } }
    private func realActivator() -> any SystemExtensionActivating {
        if let factory {
            activator = factory()
            self.factory = nil
            activator.onStateChange = { [weak self] in self?.readStates() }
        }
        return activator
    }
    public func activate(_ c: ActivationComponent) async {
        guard !uninstalling, !busy.contains(c) else { return }
        busy.insert(c)
        defer { busy.remove(c) }
        // What an uninstall said is over once something is put back.
        uninstallResult = nil
        log.append(tr("Requested activation of %@", c.title))
        await eraser?.startOver()
        let s = await realActivator().activate(c)
        states[c] = s
        if s.isActive { letSettle(c) }
        log.append(tr("%@: %@", c.title, s.title))
    }
    /// A press on a part's button. Turning one on happens at once: macOS asks itself where it has to. True means the part is on, and turning it
    /// off takes protection away, so the person is asked first.
    func pressNeedsConfirmation(_ c: ActivationComponent) -> Bool {
        if state(c).isActive { return true }
        Task { await activate(c) }
        return false
    }
    /// Starts a part again that is on but does not answer.
    public func restart(_ c: ActivationComponent) async {
        guard !uninstalling, !busy.contains(c) else { return }
        busy.insert(c)
        defer { busy.remove(c) }
        log.append(tr("Requested a restart of %@", c.title))
        states[c] = .requested
        await eraser?.startOver()
        var s = await realActivator().restart(c)
        if s.isActive {
            await waitForAnswer?(c)
            await lookAgain(c)
            // It can have been turned off in System Settings meanwhile.
            s = activator.state(of: c)
        }
        states[c] = s
        log.append(tr("%@: %@", c.title, s.title))
    }
    /// Starts the background service again when it does not answer although macOS lists it as on: launchd can have lost it. A service that is
    /// turned off, not approved or being removed is left as it is.
    func repairService() async {
        guard !uninstalling, state(.policyDaemon).isActive else { return }
        // It can have been turned off in System Settings since the last look.
        await refreshFromSystem()
        guard !uninstalling, state(.policyDaemon).isActive else { return }
        await restart(.policyDaemon)
    }
    /// A part that was just turned on is not called silent before it had the time to answer.
    private func letSettle(_ c: ActivationComponent) {
        guard let waitForAnswer else { return }
        settling.insert(c)
        Task {
            await waitForAnswer(c)
            await lookAgain(c)
            settling.remove(c)
        }
    }
    /// macOS runs one DNS proxy at a time: another app's can take the place of one that was just started.
    private func lookAgain(_ c: ActivationComponent) async {
        guard c == .dnsProxy, !uninstalling else { return }
        await activator.refreshState()
        readStates()
    }
    @ObservationIgnored private var heardSilent: ActivationComponent?
    /// A part that stops or comes back while the app runs: macOS tells nothing of it, so it is asked when the service says so. Every page that
    /// names the parts then says the same.
    func hear(silent: ActivationComponent?) {
        guard silent != heardSilent else { return }
        heardSilent = silent
        Task { await refreshFromSystem() }
    }
    /// Whether every needed part is on and answers.
    func allRun(protection: ProtectionState) -> Bool { ActivationComponent.allCases.allSatisfy { shownState($0, protection: protection).isActive } }
    /// The state to show for a part. macOS can list a part as on that is not there, so what the service and the filter say counts more.
    func shownState(_ c: ActivationComponent, protection: ProtectionState) -> ActivationState {
        let own = state(c)
        return own.isActive && !busy.contains(c) && !settling.contains(c) && protection.silentPart == c ? .notAnswering : own
    }
    /// Turns on every required part that is not running, one after the other: macOS shows one permission request at a time.
    public func activateRequired() async {
        for c in ActivationComponent.allCases where !state(c).isActive { await activate(c) }
    }
    public func deactivate(_ c: ActivationComponent) async {
        guard !uninstalling, !busy.contains(c) else { return }
        busy.insert(c)
        defer { busy.remove(c) }
        log.append(tr("Requested removal of %@", c.title))
        await eraser?.takeBackOrder()
        let real = realActivator()
        let s = await real.deactivate(c)
        states[c] = s
        if case .failed(let reason) = s {
            // It did not stop because it could not be turned off.
            states[c] = real.state(of: c)
            onRefusal?(tr("%@ could not be turned off: %@", c.title, reason))
        }
        log.append(tr("%@: %@", c.title, s.title))
    }
    public private(set) var uninstalling = false
    /// Whether parts are being turned on, turned off or removed. The app keeps running while macOS asks for the password, so during an
    /// uninstall nothing else is started.
    var isChanging: Bool { uninstalling || !busy.isEmpty }
    /// What the last uninstall did, for the page: the log below it is easy to miss.
    public private(set) var uninstallResult: String?
    /// What erases everything when an uninstall is to leave nothing behind. Set by the graph.
    var eraser: UninstallEraser?
    /// Removes every component, including ones this app session did not install (state is not remembered across launches).
    /// `erasingEverything`: when the service does not answer nothing is removed, because only the running service can erase its own files.
    public func uninstallAll(erasingEverything: Bool = false) async {
        guard !uninstalling else { return }
        uninstalling = true
        uninstallResult = nil
        dataStayed = false
        defer { uninstalling = false }
        await eraser?.takeBackOrder()
        let eraser = erasingEverything ? eraser : nil
        if let eraser, let problem = await eraser.begin() {
            log.append(problem)
            uninstallResult = problem
            return
        }
        log.append(tr("Requested uninstall of OpenConnection"))
        let order: (@MainActor () async -> String?)? = if let eraser { { await eraser.orderFromService() } } else { nil }
        var result = await realActivator().uninstallAll(beforeServiceLeaves: order)
        readStates()
        if let left = await eraser?.finish(serviceIsGone: state(.policyDaemon) == .notInstalled) {
            dataStayed = true
            result += " " + left
        }
        log.append(result)
        uninstallResult = result
    }
    /// Everything was to be erased and something could not be.
    private var dataStayed = false
    /// Whether a needed part, or data that was to be erased, is still on this Mac, so an uninstall did not finish.
    var hasLeftovers: Bool { dataStayed || ActivationComponent.allCases.contains { state($0) != .notInstalled } }
    func openApprovalSettings() { activator.openApprovalSettings() }
    /// What the activator says now. A component a request is running for keeps its own state until the request returns.
    private func readStates() {
        for c in ActivationComponent.allCases where !busy.contains(c) { states[c] = activator.state(of: c) }
        loginStart = activator.loginStart
    }
}
