import Clocks
import Combine
import DNSProxyCore
import Foundation
import PolicyWire

/// Explicit user-action entry points. At application startup only `refreshInstalledState()`, which reads, and `replaceOutdatedFilter()`, which
/// replaces a filter the user has already approved by the newer one of this app, are invoked.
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
    /// Resolver choice for the DNS proxy. There is deliberately no default resolver: the host UI must set this
    /// (explicit resolvers or `.system`) before activation, or call `configureDNSProxy(_:)` afterwards.
    var dnsProxySettings: DNSProxySettings?
    private var activation: SystemExtensionRequest?
    private var endpointSecurityActivation: SystemExtensionRequest?
    /// The replacement of an installed filter by the newer one in this app. It is asked for once per launch, and the saved configurations stay.
    private var filterUpdate: SystemExtensionRequest?
    /// Deactivation requests in flight (uninstall); their delegate callbacks must not run the activation follow-ups.
    private var deactivations: [SystemExtensionRequest] = []
    /// The same requests by identity: uninstall waits on this until every one has completed or failed.
    private let pendingDeactivations: PendingRequests<UUID>
    /// What each extension's removal answered when it failed, by identifier. Uninstall looks again before it believes one: see `stillInstalled(_:)`.
    private var failedRemovals: [String: String] = [:]
    /// How long uninstall waits for the extensions to answer (macOS asks the user to approve their removal) before it leaves the daemon alone.
    static let deactivationWaitLimit: TimeInterval = 300
    @Published private(set) var uninstallStatus = "Not uninstalled."
    private let systemExtensions: any SystemExtensionService
    private let filterConfiguration: any FilterConfigurationStore
    private let dnsProxyConfiguration: any DNSProxyConfigurationStore
    private let daemon: any DaemonRegistration
    private let signingMetadata: any SigningMetadata
    private let extensionIdentifier = ServiceNames.filterBundleIdentifier
    private let endpointSecurityIdentifier = ServiceNames.endpointSecurityBundleIdentifier

    /// `clock` is the process's, from the app's composition root: uninstall's bounded wait for the extensions runs on it.
    init(
        clock: any WallClock, systemExtensions: any SystemExtensionService, filterConfiguration: any FilterConfigurationStore,
        dnsProxyConfiguration: any DNSProxyConfigurationStore, daemon: any DaemonRegistration, signingMetadata: any SigningMetadata
    ) {
        pendingDeactivations = PendingRequests(clock: clock)
        self.systemExtensions = systemExtensions
        self.filterConfiguration = filterConfiguration
        self.dnsProxyConfiguration = dnsProxyConfiguration
        self.daemon = daemon
        self.signingMetadata = signingMetadata
        systemExtensions.delegate = self
    }

    /// Learns what is already installed (after an app relaunch every step starts idle): the extension's state from macOS, whether
    /// the saved filter and DNS proxy configurations exist and are enabled, and the daemon's registration. Only idle steps change,
    /// so a request in flight is never overwritten.
    func refreshInstalledState() async {
        if extensionStep == .idle, let found = await extensionState(extensionIdentifier) {
            if found.isEnabled && !found.isUninstalling {
                extensionStep = .completed
            } else if found.isAwaitingUserApproval {
                extensionStep = .awaitingApproval
            }
        }
        if filterConfigurationStep == .idle, await hasEnabledConfiguration(filterConfiguration) { filterConfigurationStep = .completed }
        if dnsProxyConfigurationStep == .idle, await hasEnabledConfiguration(dnsProxyConfiguration) { dnsProxyConfigurationStep = .completed }
        // An approval that is still pending can have been given since: look again. Other steps are requests in flight or finished.
        if daemonStep == .idle || daemonStep == .awaitingApproval, let found = daemon.step { daemonStep = found }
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
    /// True when the saved configuration loads, exists and is switched on.
    private func hasEnabledConfiguration(_ store: any ProviderConfigurationStore) async -> Bool {
        do { try await store.load() } catch { return false }
        return store.isConfigured && store.isEnabled
    }

    func registerPolicyDaemon() throws {
        try requireSigningMetadata()
        var refusal: (any Error)?
        do { try daemon.register() } catch { refusal = error }
        // While the user's approval is pending, register() returns or throws "Operation not permitted" (seen on macOS 27.3 at the first
        // registration): the step follows what macOS reports now, and an error counts only when approval is not what is missing.
        let reported = daemon.step
        if let refusal, reported != .awaitingApproval { throw refusal }
        switch reported {
        case .completed?:
            daemonStep = .completed
            status = "Daemon registered and enabled."
        case .awaitingApproval?:
            daemonStep = .awaitingApproval
            status = "Approve the daemon in System Settings (Login Items) to continue."
        default:
            daemonStep = .failed("macOS did not register the daemon.")
            status = "Daemon registration was requested but macOS reports it as not registered."
        }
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
                userInfo: [NSLocalizedDescriptionKey: "A real signing team and eligible provisioning are required."])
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
            uninstallStatus = "Removing \(request.identifier) failed: \(message)"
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
            uninstallStatus = outcome == .completed ? "Removed \(request.identifier)." : "Removal of \(request.identifier) completes after a restart."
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
    private func saveFilterConfiguration() async {
        do { try await filterConfiguration.load() } catch {
            filterConfigurationStep = .failed(error.localizedDescription)
            status = "Filter configuration could not load: \(error.localizedDescription)"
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
            filterConfigurationStep = .failed(error.localizedDescription)
            status = "Filter configuration failed: \(error.localizedDescription)"
        }
    }

    /// Saves and enables the NEDNSProxyManager configuration for the already activated extension, which
    /// carries both providers. macOS shows its own approval for a new DNS proxy; this method does not bypass it.
    /// Requires a successful activation first (the OS rejects a configuration for an unknown extension).
    /// Told the proxy settings each time they are configured, and nil when the proxy is disabled. The host stores them with the
    /// service settings, where the proxy extension reads them at start (macOS does not hand it `providerConfiguration`).
    var onProxySettings: ((DNSProxySettings?) -> Void)?

    func configureDNSProxy(_ settings: DNSProxySettings) {
        dnsProxySettings = settings
        onProxySettings?(settings)
        dnsProxyConfigurationStep = .requested
        Task { [weak self] in await self?.saveDNSProxyConfiguration(settings) }
    }
    private func saveDNSProxyConfiguration(_ settings: DNSProxySettings) async {
        do { try await dnsProxyConfiguration.load() } catch {
            dnsProxyConfigurationStep = .failed(error.localizedDescription)
            dnsProxyStatus = "DNS proxy configuration could not load: \(error.localizedDescription)"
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
            dnsProxyConfigurationStep = .failed(error.localizedDescription)
            dnsProxyStatus = "DNS proxy configuration failed: \(error.localizedDescription)"
        }
    }

    /// Records a new active profile in the proxy settings and, when the proxy is already configured, saves them again.
    /// The OS restarts the proxy on a saved change and hands the extension the new options, which is how a profile
    /// switch reaches the provider (the service exposes the active profile to the agent role only). Does nothing when
    /// the profile is unchanged or no settings exist yet, so it cannot configure a proxy by itself.
    func applyDNSActiveProfile(_ id: String?) {
        guard var settings = dnsProxySettings, settings.activeProfile != id else { return }
        settings.activeProfile = id
        dnsProxySettings = settings
        if dnsProxyConfigurationStep == .completed { configureDNSProxy(settings) }
    }

    /// Removes everything this app installed, in an order that can never leave connections blocked: first the filter and
    /// DNS proxy configurations (traffic stops going through the extension), then the extensions, and the policy daemon
    /// last, so no running filter is ever left without its service: an extension that could not be removed keeps the daemon registered.
    /// macOS asks the user to approve removing an extension.
    func uninstallAll() async {
        uninstallStatus = "Removing the network filter and DNS proxy configurations…"
        failedRemovals = [:]
        let filterError = await removeConfiguration(filterConfiguration)
        let dnsError = await removeConfiguration(dnsProxyConfiguration)
        filterConfigurationStep = .idle
        dnsProxyConfigurationStep = .idle
        for identifier in [extensionIdentifier, endpointSecurityIdentifier] {
            let request = SystemExtensionRequest(kind: .deactivation, identifier: identifier)
            deactivations.append(request)
            pendingDeactivations.begin(request.id)
            systemExtensions.submit(request)
        }
        // The daemon goes away only after every extension has answered (completed or failed). Approval can take as long as the user needs.
        uninstallStatus = "Waiting for macOS to remove the extensions (approve it if asked)…"
        let extensionsAnswered = await pendingDeactivations.waitUntilEmpty(limit: Self.deactivationWaitLimit)
        var removalErrors: [String] = []
        for (identifier, message) in failedRemovals.sorted(by: { $0.key < $1.key }) {
            if await stillInstalled(identifier) { removalErrors.append("\(identifier): \(message)") } else { markRemoved(identifier) }
        }
        var daemonError: String?
        if !extensionsAnswered {
            daemonError = "left registered because macOS has not finished removing the extensions; run Uninstall again after approving"
        } else if !removalErrors.isEmpty {
            daemonError = "left registered because an extension could not be removed; run Uninstall again"
        } else {
            do { try await daemon.unregister() } catch { daemonError = error.localizedDescription }
            daemonStep = .idle
        }
        let configurationErrors = [filterError.map { "filter: \($0)" }, dnsError.map { "DNS proxy: \($0)" }].compactMap { $0 }
        let problems = configurationErrors + removalErrors + [daemonError.map { "daemon: \($0)" }].compactMap { $0 }
        uninstallStatus =
            problems.isEmpty
            ? "Configurations removed, extensions removed or scheduled for removal, daemon unregistered."
            : "Uninstall finished with problems — " + problems.joined(separator: "; ")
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
        do { try await store.load() } catch { return error.localizedDescription }
        guard store.isConfigured else { return nil }
        do {
            try await store.remove()
            return nil
        } catch {
            // A configuration that was never saved reports "does not exist" here; gone is what uninstall wants.
            try? await store.load()
            return store.isConfigured ? error.localizedDescription : nil
        }
    }

    /// Disables (without removing) the saved DNS proxy configuration, e.g. after the user turns the proxy off.
    func disableDNSProxy() {
        onProxySettings?(nil)
        Task { [weak self] in await self?.saveDisabledDNSProxy() }
    }
    private func saveDisabledDNSProxy() async {
        do { try await dnsProxyConfiguration.load() } catch {
            dnsProxyStatus = "DNS proxy configuration could not load: \(error.localizedDescription)"
            return
        }
        do {
            try await dnsProxyConfiguration.saveDisabled()
            dnsProxyConfigurationStep = .idle
            dnsProxyStatus = "DNS proxy disabled."
        } catch {
            dnsProxyConfigurationStep = .failed(error.localizedDescription)
            dnsProxyStatus = "DNS proxy could not be disabled: \(error.localizedDescription)"
        }
    }
}
