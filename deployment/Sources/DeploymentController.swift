import Clocks
import Combine
import DNSProxyCore
import Foundation
import OpenConnectionKit
import PolicyWire

/// Explicit user-action entry points. At application startup only `refreshInstalledState()`, which reads, and `renewOutdatedDaemon()` and
/// `replaceOutdatedFilter()`, which bring a service and a filter the user has already approved up to this app, are invoked.
/// The existing app UI must wire these actions only after reviewing installed product identities.
/// One system extension carries both the content-filter and the DNS-proxy provider, so a single
/// activation request enables both; each provider then has its own manager configuration.
/// The platform sits behind the ports of `DeploymentPorts.swift`; `DeploymentController.live(clock:)` (DeploymentPlatform.swift) wires the real ones.
@MainActor final class DeploymentController: ObservableObject, SystemExtensionServiceDelegate {
    @Published private(set) var status = "Deployment has not been requested."
    /// Separate from `status`: the DNS proxy is configured next to the filter but can fail or be unset independently.
    @Published private(set) var dnsProxyStatus = "DNS proxy has not been configured."
    @Published private(set) var daemonStep = DeploymentStep.idle
    @Published private(set) var extensionStep = DeploymentStep.idle
    /// The Endpoint Security extension is a second, independent system extension. It needs the endpoint-security.client entitlement, root and
    /// the user's Full Disk Access approval; nothing here requests any of that on its own.
    @Published private(set) var endpointSecurityStep = DeploymentStep.idle
    @Published private(set) var endpointSecurityStatus = "Endpoint Security extension has not been requested."
    @Published private(set) var filterConfigurationStep = DeploymentStep.idle
    @Published private(set) var dnsProxyConfigurationStep = DeploymentStep.idle
    /// The DNS proxy's configuration is saved and macOS has it switched off, as of the last look.
    @Published private(set) var dnsProxyIsSwitchedOff = false
    /// Resolver choice for the DNS proxy. There is deliberately no default resolver: the host UI must set this
    /// (explicit resolvers or `.system`) before activation, or call `configureDNSProxy(_:)` afterwards.
    var dnsProxySettings: DNSProxySettings?
    private var activation: SystemExtensionRequest?
    private var endpointSecurityActivation: SystemExtensionRequest?
    /// The replacement of an installed filter by the newer one in this app. It is asked for once per launch, and the saved configurations stay.
    private var filterUpdate: SystemExtensionRequest?
    private var hasRenewedDaemon = false
    /// Deactivation requests in flight (uninstall); their delegate callbacks must not run the activation follow-ups.
    private var deactivations: [SystemExtensionRequest] = []
    /// The same requests by identity: uninstall waits on this until every one has completed or failed.
    private let clock: any WallClock
    private let pendingDeactivations: PendingRequests<UUID>
    /// What each extension's removal answered when it failed, by identifier. Uninstall looks again before it believes one: see `stillInstalled(_:)`.
    private var failedRemovals: [String: String] = [:]
    /// How long uninstall waits for the extensions to answer before it leaves the daemon alone. macOS answers once the user has typed the password or
    /// cancelled, so this only ends a wait nobody comes back to: five minutes were over before a user who had stepped away typed it.
    static let deactivationWaitLimit: TimeInterval = 24 * 60 * 60
    @Published private(set) var uninstallStatus = "Not uninstalled."
    private let systemExtensions: any SystemExtensionService
    private let filterConfiguration: any FilterConfigurationStore
    private let dnsProxyConfiguration: any DNSProxyConfigurationStore
    private let daemon: any DaemonRegistration
    private let loginItem: any LoginItemRegistration
    private let signingMetadata: any SigningMetadata
    private let extensionIdentifier = ServiceNames.filterBundleIdentifier
    private let endpointSecurityIdentifier = ServiceNames.endpointSecurityBundleIdentifier

    /// `clock` is the process's, from the app's composition root: uninstall's bounded wait for the extensions and the pauses of a restart run on it.
    init(
        clock: any WallClock, systemExtensions: any SystemExtensionService, filterConfiguration: any FilterConfigurationStore,
        dnsProxyConfiguration: any DNSProxyConfigurationStore, daemon: any DaemonRegistration,
        loginItem: any LoginItemRegistration, signingMetadata: any SigningMetadata
    ) {
        self.clock = clock
        pendingDeactivations = PendingRequests(clock: clock)
        self.systemExtensions = systemExtensions
        self.filterConfiguration = filterConfiguration
        self.dnsProxyConfiguration = dnsProxyConfiguration
        self.daemon = daemon
        self.loginItem = loginItem
        self.signingMetadata = signingMetadata
        systemExtensions.delegate = self
    }

    /// Learns what is already installed (after an app relaunch every step starts idle): the extension's state from macOS, whether
    /// the saved filter and DNS proxy configurations exist and are enabled, and the daemon's registration. A request in flight is never
    /// overwritten. A configuration that was on is read again: the person can turn it off in System Settings. Returns whether an extension that waited
    /// for the person was allowed, which macOS tells only the launch of the app that had asked.
    @discardableResult func refreshInstalledState() async -> Bool {
        let waited = extensionStep == .awaitingApproval && activation == nil
        if extensionStep == .idle || waited, let found = await extensionState(extensionIdentifier) {
            if found.isEnabled && !found.isUninstalling {
                extensionStep = .completed
            } else if found.isAwaitingUserApproval {
                extensionStep = .awaitingApproval
            }
        }
        await readAgain(\.filterConfigurationStep, from: filterConfiguration)
        await readAgain(\.dnsProxyConfigurationStep, from: dnsProxyConfiguration)
        dnsProxyIsSwitchedOff = dnsProxyConfiguration.isConfigured && !dnsProxyConfiguration.isEnabled
        // An approval can have been given since, or taken back in System Settings: look again. Other steps are requests in flight or failed.
        if daemonStep == .idle || daemonStep == .awaitingApproval, let found = daemon.step { daemonStep = found }
        if daemonStep == .completed { daemonStep = daemon.step ?? .idle }
        return waited && extensionStep == .completed
    }
    /// An update of the app brings a new filter, but macOS keeps running the installed one until it is asked to replace it. Only an enabled,
    /// older version is replaced: nothing is installed that the user has not approved before, and macOS asks nothing again.
    func replaceOutdatedFilter() async {
        guard filterUpdate == nil, activation == nil, extensionStep == .completed, (try? requireSigningMetadata()) != nil,
            let installed = await extensionState(extensionIdentifier), installed.isEnabled, !installed.isUninstalling,
            let bundled = systemExtensions.bundledVersion(ofExtension: extensionIdentifier),
            bundled.compare(installed.version, options: .numeric) == .orderedDescending, filterUpdate == nil, activation == nil
        else { return }
        let request = SystemExtensionRequest(kind: .activation, identifier: extensionIdentifier)
        filterUpdate = request
        status = "Updating the filter from build \(installed.version) to \(bundled)."
        systemExtensions.submit(request)
    }
    /// Several versions can be listed (an old one waiting to be removed on restart): the enabled one wins.
    private func extensionState(_ identifier: String) async -> ExtensionState? {
        let states = await systemExtensions.installedStates(ofExtension: identifier)
        return states?.first { $0.isEnabled && !$0.isUninstalling } ?? states?.first
    }
    /// On when the saved configuration exists and is switched on. One that cannot be read changes nothing.
    private func readAgain(
        _ step: ReferenceWritableKeyPath<DeploymentController, DeploymentStep>, from store: any ProviderConfigurationStore
    ) async {
        func isSettled() -> Bool { self[keyPath: step] == .idle || self[keyPath: step] == .completed }
        guard isSettled(), (try? await store.load()) != nil, isSettled() else { return }
        let found: DeploymentStep = store.isConfigured && store.isEnabled ? .completed : .idle
        if self[keyPath: step] != found { self[keyPath: step] = found }
    }

    /// Registers the daemon. Installing it for the first time also lets macOS open the app at login, so its questions and its menu bar item are
    /// there after a restart. A repair of an installed daemon leaves that as the person chose it.
    func registerPolicyDaemon() throws {
        try requireSigningMetadata()
        let isNew = daemon.step == nil
        try register(isNew: isNew, readsTheJob: isNew)
    }
    /// Starts a daemon that has gone although macOS still lists it as enabled: registering it again does nothing then, so it is taken out of
    /// the list first. macOS can need a moment between the two. It is no first installation, so the login item stays as the person chose it.
    func restartPolicyDaemon() async throws {
        try requireSigningMetadata()
        daemonStep = .requested
        daemon.isBeingRenewed = true
        var isOut = true
        do { try await daemon.unregister() } catch { isOut = daemon.step == nil }
        for attempt in 1...Self.registrationAttempts {
            var refusal: (any Error)?
            do { try register(isNew: false, readsTheJob: isOut) } catch { refusal = error }
            if refusal == nil, daemonStep == .completed || daemonStep == .awaitingApproval { return }
            if attempt < Self.registrationAttempts {
                try? await clock.sleep(for: 1)
            } else if let refusal {
                daemonStep = .failed(errorText(refusal))
                throw refusal
            }
        }
    }
    private static let registrationAttempts = 5
    /// Registers an approved daemon again when this app describes its job in another way than the one it was registered from. The filter holds
    /// new connections for the moment this takes. Once per launch: a Mac that refuses is not asked over and over. An app that ended between
    /// taking the job out and putting it in again puts it in now, or the Mac would stay without the service.
    func renewOutdatedDaemon() async {
        let isUnfinished = daemonStep == .idle && daemon.isBeingRenewed
        guard !hasRenewedDaemon, isUnfinished || (daemonStep == .completed && daemon.isOutdated), (try? requireSigningMetadata()) != nil else { return }
        hasRenewedDaemon = true
        try? await restartPolicyDaemon()
    }
    /// `readsTheJob`: macOS had the job out of its list, so this registration reads the description in this app. A listed job keeps the old one.
    private func register(isNew: Bool, readsTheJob: Bool) throws {
        var refusal: (any Error)?
        do { try daemon.register() } catch { refusal = error }
        // While the user's approval is pending, register() returns or throws "Operation not permitted" (seen on macOS 27.3 at the first
        // registration): the step follows what macOS reports now, and an error counts only when approval is not what is missing.
        let reported = daemon.step
        if let refusal, reported != .awaitingApproval { throw refusal }
        // Also when register() threw for the missing approval: macOS has the job, and renewing it later would stop a service that is up to date.
        if readsTheJob, reported != nil { daemon.rememberRegisteredJob() }
        // Protection does not depend on it, so a refusal is no failure of the installation: the setting shows what macOS reports.
        if isNew, reported != nil { try? loginItem.register() }
        if reported != nil { daemon.isBeingRenewed = false }
        switch reported {
        case .completed?:
            daemonStep = .completed
            status = "Daemon registered and enabled."
        case .awaitingApproval?:
            daemonStep = .awaitingApproval
            status = "Approve the daemon in System Settings (Login Items) to continue."
        default:
            daemonStep = .failed(tr("macOS did not start the background service."))
            status = "Daemon registration was requested but macOS reports it as not registered."
        }
    }
    /// Whether macOS opens the app at login, as it reports it now.
    var loginItemStep: DeploymentStep? { loginItem.step }
    /// Registers or removes the app as a login item. An approval that is still missing is no error: `loginItemStep` says so.
    func setOpensAtLogin(_ opens: Bool) async throws {
        try requireSigningMetadata()
        guard opens else {
            if loginItem.step != nil { try await loginItem.unregister() }
            return
        }
        do { try loginItem.register() } catch { if loginItem.step == nil { throw error } }
    }
    func activateFilter() throws {
        try requireSigningMetadata()
        guard activation == nil else { return }
        let request = SystemExtensionRequest(kind: .activation, identifier: extensionIdentifier)
        activation = request
        extensionStep = .requested
        status = "System extension activation requested."
        systemExtensions.submit(request)
    }
    /// Explicit user action, like `activateFilter()`; independent of it. The filter and DNS proxy keep working without this extension.
    func activateEndpointSecurity() throws {
        try requireSigningMetadata()
        guard endpointSecurityActivation == nil else { return }
        let request = SystemExtensionRequest(kind: .activation, identifier: endpointSecurityIdentifier)
        endpointSecurityActivation = request
        endpointSecurityStep = .requested
        endpointSecurityStatus = "Endpoint Security extension activation requested."
        systemExtensions.submit(request)
    }
    private func requireSigningMetadata() throws {
        guard let team = signingMetadata.team, team.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else {
            throw NSError(
                domain: "OpenConnection.Deployment", code: 1,
                userInfo: [NSLocalizedDescriptionKey: tr("This copy of OpenConnection is not signed, so macOS does not let it add its parts.")])
        }
    }
    private func isEndpointSecurity(_ request: SystemExtensionRequest) -> Bool { request.identifier == endpointSecurityIdentifier }
    func systemExtensionNeedsUserApproval(_ request: SystemExtensionRequest) {
        if isEndpointSecurity(request) {
            endpointSecurityStep = .awaitingApproval
            endpointSecurityStatus = "Approve the Endpoint Security extension in System Settings (it also needs Full Disk Access)."
            return
        }
        extensionStep = .awaitingApproval
        status = "Approve the extension in macOS System Settings to continue."
    }
    func systemExtension(_ request: SystemExtensionRequest, didFailWithMessage message: String) {
        if let index = deactivations.firstIndex(of: request) {
            deactivations.remove(at: index)
            uninstallStatus = UninstallText.failed(request.identifier, message)
            failedRemovals[request.identifier] = message
            pendingDeactivations.end(request.id)
            return
        }
        if isEndpointSecurity(request) {
            endpointSecurityActivation = nil
            endpointSecurityStep = .failed(message)
            endpointSecurityStatus = "Endpoint Security activation failed: \(message)"
            return
        }
        if request == filterUpdate {
            // The installed version keeps running.
            status = "The filter could not be updated and the installed version stays: \(message)"
            return
        }
        activation = nil
        extensionStep = .failed(message)
        status = "Activation failed: \(message)"
    }
    func systemExtension(_ request: SystemExtensionRequest, replacing existing: String, with replacement: String) -> ReplacementDecision {
        // Only ever replace one of our own two extensions with a new version of the same extension.
        guard existing == replacement, [extensionIdentifier, endpointSecurityIdentifier].contains(replacement), replacement == request.identifier
        else { return .cancel }
        return .replace
    }
    func systemExtension(_ request: SystemExtensionRequest, didFinishWith outcome: SystemExtensionOutcome) {
        if let index = deactivations.firstIndex(of: request) {
            deactivations.remove(at: index)
            markRemoved(request.identifier)
            failedRemovals[request.identifier] = nil
            uninstallStatus = UninstallText.removed(request.identifier, outcome)
            pendingDeactivations.end(request.id)
            return
        }
        if isEndpointSecurity(request) {
            endpointSecurityActivation = nil
            if outcome == .completed {
                endpointSecurityStep = .completed
                endpointSecurityStatus = "Endpoint Security extension activated. Runtime verification is still required."
            } else {
                endpointSecurityStep = .awaitingApproval
                endpointSecurityStatus = "macOS reports the Endpoint Security extension needs a restart before completion."
            }
            return
        }
        if request == filterUpdate {
            extensionStep = .completed
            status = outcome == .completed ? "Filter updated." : "The filter update completes after a restart."
            return
        }
        activation = nil
        guard outcome == .completed else {
            extensionStep = .awaitingApproval
            status = "macOS reports activation needs a restart before completion."
            return
        }
        extensionStep = .completed
        configureFilter()
        if let settings = dnsProxySettings {
            configureDNSProxy(settings)
        } else {
            // Activating only the filter brings the proxy's provider with it. Nobody asked for the proxy, so it has not failed.
            dnsProxyConfigurationStep = .idle
            dnsProxyStatus = "DNS proxy not configured: no resolver settings were supplied."
        }
    }

    /// Saves and enables the filter configuration for the activated extension. Also how a failed save is tried again: macOS refuses it with
    /// "permission denied" when its approval prompt goes unanswered for about a minute.
    func configureFilter() {
        filterConfigurationStep = .requested
        Task { [weak self] in await self?.saveFilterConfiguration() }
    }
    /// Switches the filter off at macOS, which works without the background service. It stays installed and approved. Returns why it did not work:
    /// the filter then still does what it did, and may keep everything blocked, so the step goes on saying what macOS says.
    func disableFilter() async -> String? {
        do {
            try await filterConfiguration.load()
            try await filterConfiguration.saveDisabled()
            filterConfigurationStep = .idle
            status = "Filter disabled."
            return nil
        } catch {
            status = "Filter could not be disabled: \(errorText(error))"
            await readAgain(\.filterConfigurationStep, from: filterConfiguration)
            return errorText(error)
        }
    }
    /// Has macOS start the filter again: it does so when the configuration is switched off and on. Nothing was filtered before either.
    func restartFilter() async {
        filterConfigurationStep = .requested
        if (try? await filterConfiguration.load()) != nil { try? await filterConfiguration.saveDisabled() }
        await saveFilterConfiguration()
    }
    /// The same for the DNS proxy, up to the point where it is configured again. Its stored settings stay.
    func stopDNSProxyForRestart() async {
        if (try? await dnsProxyConfiguration.load()) != nil { try? await dnsProxyConfiguration.saveDisabled() }
    }
    private func saveFilterConfiguration() async {
        do { try await filterConfiguration.load() } catch {
            filterConfigurationStep = .failed(errorText(error))
            status = "Filter configuration could not load: \(errorText(error))"
            return
        }
        let configuration = FilterConfiguration(
            description: "OpenConnection application firewall", organization: "OpenConnection", filterSockets: true, filterPackets: false,
            providerBundleIdentifier: extensionIdentifier)
        do {
            try await filterConfiguration.saveEnabled(configuration)
            filterConfigurationStep = .completed
            status = "Filter configuration saved. Runtime verification is still required."
        } catch {
            filterConfigurationStep = .failed(errorText(error))
            status = "Filter configuration failed: \(errorText(error))"
        }
    }

    /// Saves and enables the NEDNSProxyManager configuration for the already activated extension, which
    /// carries both providers. macOS shows its own approval for a new DNS proxy; this method does not bypass it.
    /// Requires a successful activation first (the OS rejects a configuration for an unknown extension).
    /// Told the proxy settings each time they are configured, and nil when the proxy is disabled. The host stores them with the
    /// service settings, where the proxy extension reads them at start and after a change (macOS does not hand it `providerConfiguration`).
    var onProxySettings: ((DNSProxySettings?) -> Void)?

    func configureDNSProxy(_ settings: DNSProxySettings) {
        dnsProxySettings = settings
        onProxySettings?(settings)
        dnsProxyConfigurationStep = .requested
        Task { [weak self] in await self?.saveDNSProxyConfiguration(settings) }
    }
    private func saveDNSProxyConfiguration(_ settings: DNSProxySettings) async {
        do { try await dnsProxyConfiguration.load() } catch {
            dnsProxyConfigurationStep = .failed(errorText(error))
            dnsProxyStatus = "DNS proxy configuration could not load: \(errorText(error))"
            return
        }
        let configuration = DNSProxyConfiguration(
            description: "OpenConnection DNS proxy", providerBundleIdentifier: extensionIdentifier,
            providerConfiguration: settings.providerConfiguration())
        do {
            try await dnsProxyConfiguration.saveEnabled(configuration)
            dnsProxyConfigurationStep = .completed
            dnsProxyStatus = "DNS proxy configuration saved. Runtime verification is still required."
        } catch {
            dnsProxyConfigurationStep = .failed(errorText(error))
            dnsProxyStatus = "DNS proxy configuration failed: \(errorText(error))"
        }
    }

    /// Records a new active profile for the next time the proxy is configured. The running proxy asks the service for the profile itself, so
    /// nothing is saved. Does nothing when no settings exist yet, so it cannot configure a proxy by itself.
    func applyDNSActiveProfile(_ id: String?) {
        dnsProxySettings?.activeProfile = id
    }

    /// Removes everything this app installed, in an order that can never leave connections blocked: first the filter and
    /// DNS proxy configurations (traffic stops going through the extension), then the extensions, and the policy daemon
    /// last, so no running filter is ever left without its service: an extension that could not be removed keeps the daemon registered.
    /// macOS asks the user to approve removing an extension. `beforeServiceLeaves` runs when only the daemon is left; a reason it answers with
    /// keeps the daemon.
    func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)? = nil) async {
        uninstallStatus = tr("Turning off the network filter and the DNS proxy…")
        failedRemovals = [:]
        let filterError = await removeConfiguration(filterConfiguration)
        let dnsError = await removeConfiguration(dnsProxyConfiguration)
        filterConfigurationStep = .idle
        dnsProxyConfigurationStep = .idle
        for identifier in [extensionIdentifier, endpointSecurityIdentifier] {
            // macOS asks for the password before it looks whether there is anything to remove.
            guard await stillInstalled(identifier) else {
                markRemoved(identifier)
                continue
            }
            let request = SystemExtensionRequest(kind: .deactivation, identifier: identifier)
            deactivations.append(request)
            pendingDeactivations.begin(request.id)
            systemExtensions.submit(request)
        }
        // The daemon goes away only after every extension has answered (completed or failed). Approval can take as long as the user needs.
        uninstallStatus = tr("Waiting for macOS to remove the parts. Allow it if macOS asks…")
        let extensionsAnswered = await pendingDeactivations.waitUntilEmpty(limit: Self.deactivationWaitLimit)
        var removalErrors: [String] = []
        for (identifier, message) in failedRemovals.sorted(by: { $0.key < $1.key }) {
            if await stillInstalled(identifier) {
                removalErrors.append(UninstallText.failed(identifier, message))
            } else {
                markRemoved(identifier)
            }
        }
        var registrationErrors: [String] = []
        if !extensionsAnswered {
            registrationErrors = [tr("The background service stays until macOS has removed the other parts. Allow that, then uninstall again.")]
        } else if !removalErrors.isEmpty {
            registrationErrors = [tr("The background service stays, so that the network filter is never left without it. Uninstall again.")]
        } else if let reason = await beforeServiceLeaves?() {
            registrationErrors = [reason]
        } else {
            registrationErrors = await removeRegistrations()
        }
        let problems = UninstallText.settingsLeft(filter: filterError, dnsProxy: dnsError) + removalErrors + registrationErrors
        uninstallStatus = UninstallText.summary(problems: problems)
    }
    /// Takes the daemon and the login item out of macOS's lists. Returns what stayed and why.
    private func removeRegistrations() async -> [String] {
        var problems: [String] = []
        // Whoever uninstalls does not get the service back at the next start of the app, also when macOS no longer lists it.
        daemon.isBeingRenewed = false
        do { try await daemon.unregister() } catch {
            // macOS answers with an error for a service it does not list, and that one is gone.
            if daemon.step != nil { problems.append(tr("%@ could not be removed. %@", ActivationComponent.policyDaemon.title, errorText(error))) }
        }
        // One that could not be taken out is still there, and the app then keeps its files.
        daemonStep = problems.isEmpty ? .idle : daemon.step ?? .idle
        if loginItem.step != nil {
            do { try await loginItem.unregister() } catch { problems.append(tr("OpenConnection still opens at login. %@", errorText(error))) }
        }
        return problems
    }
    /// Whether an extension whose removal failed is still there. Removing one that was never activated (Endpoint Security is optional) fails too, and
    /// gone is what uninstall wants. A lookup that fails counts as still there: the daemon then stays, which can be repaired by running Uninstall again.
    private func stillInstalled(_ identifier: String) async -> Bool {
        guard let states = await systemExtensions.installedStates(ofExtension: identifier) else { return true }
        return states.contains { !$0.isUninstalling }
    }
    private func markRemoved(_ identifier: String) {
        if identifier == extensionIdentifier { extensionStep = .idle } else { endpointSecurityStep = .idle }
    }
    /// The reason the saved configuration could not be removed, or nil when it is gone (or was never saved).
    private func removeConfiguration(_ store: any ProviderConfigurationStore) async -> String? {
        do { try await store.load() } catch { return errorText(error) }
        guard store.isConfigured else { return nil }
        do {
            try await store.remove()
            return nil
        } catch {
            // A configuration that was never saved reports "does not exist" here; gone is what uninstall wants.
            try? await store.load()
            return store.isConfigured ? errorText(error) : nil
        }
    }

    /// Disables (without removing) the saved DNS proxy configuration, e.g. after the user turns the proxy off.
    func disableDNSProxy() {
        dnsProxySettings = nil
        onProxySettings?(nil)
        Task { [weak self] in await self?.saveDisabledDNSProxy() }
    }
    private func saveDisabledDNSProxy() async {
        do { try await dnsProxyConfiguration.load() } catch {
            dnsProxyStatus = "DNS proxy configuration could not load: \(errorText(error))"
            return
        }
        do {
            try await dnsProxyConfiguration.saveDisabled()
            dnsProxyConfigurationStep = .idle
            dnsProxyStatus = "DNS proxy disabled."
        } catch {
            dnsProxyConfigurationStep = .failed(errorText(error))
            dnsProxyStatus = "DNS proxy could not be disabled: \(errorText(error))"
        }
    }
}
