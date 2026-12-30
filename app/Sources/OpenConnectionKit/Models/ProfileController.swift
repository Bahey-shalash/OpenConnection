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
    /// Set when automatic switching meets an unknown network and the setting is "Ask".
    public private(set) var networkQuestion: NetworkContext?
    public private(set) var lastSwitchNote: String?
    /// Called with a short sentence when automatic switching changes the profile.
    public var onSwitch: ((String) -> Void)?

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
    public func addNetwork(_ match: NetworkMatch, to id: String) throws {
        guard var p = store.profiles.first(where: { $0.id == id }) else { throw ProfileError.unknown }
        p.networks.append(match)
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
        if let id {
            guard let p = store.profiles.first(where: { $0.id == id }) else { throw ProfileError.unknown }
            store.activeProfileID = id
            if !store.isRemote { store.mode = p.mode }  // the service applies the profile's mode itself
        } else {
            store.activeProfileID = nil
        }
    }
    /// Called by the OS adapter when the network changes.
    public func networkChanged(_ context: NetworkContext, known: Bool? = nil) {
        guard store.settings.profiles.automaticSwitching else { return }
        networkQuestion = nil
        do {
            if let match = store.configuration.automaticProfile(for: context) {
                try activate(match.id)
                lastSwitchNote = tr("Switched to %@.", match.name)
                onSwitch?(tr("Profile %@ is active.", match.name))
                return
            }
            let s = store.settings.profiles
            switch s.unknownNetwork {
            case .ask:
                networkQuestion = context
                lastSwitchNote = tr("Unknown network. Choose a profile.")
            case .deactivate:
                try activate(nil)
                lastSwitchNote = tr("Unknown network. Profile deactivated.")
            case .nothing: lastSwitchNote = tr("Unknown network. No change.")
            case .activate:
                try activate(s.unknownNetworkProfileID)
                lastSwitchNote = tr("Unknown network. Applied the chosen default profile.")
            }
        } catch { lastSwitchNote = errorText(error) }
    }
    /// Closes the new-network question without choosing. It is asked again at the next join.
    public func decideLater() { networkQuestion = nil }
    public func answerNetworkQuestion(profileID: String?, remember: Bool) throws {
        guard let context = networkQuestion else { return }
        try activate(profileID)
        if remember, let profileID {
            let match = NetworkMatch(
                interfaceName: context.interfaceName.flatMap { context.networkFingerprint == nil && context.wifiSSID == nil ? $0 : nil },
                networkFingerprint: context.networkFingerprint, wifiSSID: context.wifiSSID, vpnRemoteHostname: context.vpnRemoteHostname)
            if match.interfaceName != nil || match.networkFingerprint != nil || match.wifiSSID != nil || match.vpnRemoteHostname != nil {
                try addNetwork(match, to: profileID)
            }
        }
        networkQuestion = nil
    }
}

/// Reports every component as not installed. Used until the user presses an install button, so no real controller exists before then.
@MainActor final class NotYetRequestedActivator: SystemExtensionActivating {
    func state(of component: ActivationComponent) -> ActivationState { .notInstalled }
    func activate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
    func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
    func activeProfileDidChange(_ id: String?) {}
    func uninstallAll() async -> String { tr("Nothing to uninstall.") }
}

@MainActor @Observable public final class ActivationModel {
    public private(set) var states: [ActivationComponent: ActivationState] = [:] {
        didSet { if state(.dnsProxy).isActive, oldValue[.dnsProxy]?.isActive != true { onDNSProxyActive?() } }
    }
    /// The DNS proxy was turned on, or found to be on. It takes a moment until it runs and says with which settings.
    @ObservationIgnored var onDNSProxyActive: (() -> Void)?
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
    public func refreshFromSystem() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let source = realActivator()
        await source.refreshState()
        readStates()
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
    public var canRunFilter: Bool { ActivationComponent.allCases.filter(\.required).allSatisfy { state($0).isActive } }
    private func realActivator() -> any SystemExtensionActivating {
        if let factory {
            activator = factory()
            self.factory = nil
            activator.onStateChange = { [weak self] in self?.readStates() }
        }
        return activator
    }
    public func activate(_ c: ActivationComponent) async {
        guard !busy.contains(c) else { return }
        busy.insert(c)
        defer { busy.remove(c) }
        log.append(tr("Requested activation of %@", c.title))
        let s = await realActivator().activate(c)
        states[c] = s
        if s.isActive { letSettle(c) }
        log.append(tr("%@: %@", c.title, s.title))
    }
    /// Starts a part again that is on but does not answer.
    public func restart(_ c: ActivationComponent) async {
        guard !busy.contains(c) else { return }
        busy.insert(c)
        defer { busy.remove(c) }
        log.append(tr("Requested a restart of %@", c.title))
        states[c] = .requested
        var s = await realActivator().restart(c)
        if s.isActive {
            await waitForAnswer?(c)
            // It can have been turned off in System Settings meanwhile.
            s = activator.state(of: c)
        }
        states[c] = s
        log.append(tr("%@: %@", c.title, s.title))
    }
    /// A part that was just turned on is not called silent before it had the time to answer.
    private func letSettle(_ c: ActivationComponent) {
        guard let waitForAnswer else { return }
        settling.insert(c)
        Task {
            await waitForAnswer(c)
            settling.remove(c)
        }
    }
    /// The state to show for a part. macOS can list a part as on that is not there, so what the service and the filter say counts more.
    func shownState(_ c: ActivationComponent, protection: ProtectionState) -> ActivationState {
        let own = state(c)
        return own.isActive && !busy.contains(c) && !settling.contains(c) && protection.silentPart == c ? .notAnswering : own
    }
    /// Turns on every required part that is not running, one after the other: macOS shows one permission request at a time.
    public func activateRequired() async {
        for c in ActivationComponent.allCases where c.required && !state(c).isActive { await activate(c) }
    }
    public func deactivate(_ c: ActivationComponent) async {
        guard !busy.contains(c) else { return }
        busy.insert(c)
        defer { busy.remove(c) }
        log.append(tr("Requested removal of %@", c.title))
        let s = await realActivator().deactivate(c)
        states[c] = s
        log.append(tr("%@: %@", c.title, s.title))
    }
    public private(set) var uninstalling = false
    /// What the last uninstall did, for the page: the log below it is easy to miss.
    public private(set) var uninstallResult: String?
    /// What erases the history when an uninstall is to take it along. Set by the graph.
    var historyEraser: HistoryEraser?
    /// Removes every component, including ones this app session did not install (state is not remembered across launches).
    /// `erasingHistory`: the history goes first, because only the running service can erase its own. When it cannot, nothing is removed.
    public func uninstallAll(erasingHistory: Bool = false) async {
        guard !uninstalling else { return }
        uninstalling = true
        uninstallResult = nil
        defer { uninstalling = false }
        if erasingHistory, let historyEraser {
            guard await historyEraser.erase() != nil else {
                let message = tr("The history could not be erased, so nothing was removed. %@", historyEraser.mirror.syncMessage ?? "")
                log.append(message)
                uninstallResult = message
                return
            }
            log.append(tr("Erased the history"))
        }
        log.append(tr("Requested uninstall of OpenConnection"))
        let result = await realActivator().uninstallAll()
        // Connections went on while macOS asked about the removal, and the app kept listing their places.
        if erasingHistory { historyEraser?.forgetHere() }
        log.append(result)
        uninstallResult = result
        readStates()
    }
    /// Whether a needed part is still on this Mac, so an uninstall did not finish.
    var hasLeftovers: Bool { ActivationComponent.allCases.contains { $0.required && state($0) != .notInstalled } }
    func openApprovalSettings() { activator.openApprovalSettings() }
    /// What the activator says now. A component a request is running for keeps its own state until the request returns.
    private func readStates() {
        for c in ActivationComponent.allCases where !busy.contains(c) { states[c] = activator.state(of: c) }
        loginStart = activator.loginStart
    }
}
