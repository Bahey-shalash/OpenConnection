import Clocks
import DNSProxyCore
import Foundation
import SwiftUI
import NetworkExtension
import SystemExtensions
import ServiceManagement
import PolicyWire

/// Explicit user-action entry points. No method is invoked on application startup.
/// The existing app UI must wire these actions only after reviewing installed product identities.
/// One system extension carries both the content-filter and the DNS-proxy provider, so a single
/// activation request enables both; each provider then has its own manager configuration.
@MainActor final class DeploymentController: NSObject, ObservableObject, @preconcurrency OSSystemExtensionRequestDelegate {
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
    private var activation: OSSystemExtensionRequest?
    private var endpointSecurityActivation: OSSystemExtensionRequest?
    /// Deactivation requests in flight (uninstall); their delegate callbacks must not run the activation follow-ups.
    private var deactivations: [OSSystemExtensionRequest] = []
    /// The same requests by identity: uninstall waits on this until every one has completed or failed.
    private let pendingDeactivations: PendingRequests<ObjectIdentifier>
    /// How long uninstall waits for the extensions to answer (macOS asks the user to approve their removal) before it leaves the daemon alone.
    private static let deactivationWaitLimit: TimeInterval = 300
    @Published private(set) var uninstallStatus = "Not uninstalled."
    private let filterManager = NEFilterManager.shared()
    private let dnsProxyManager = NEDNSProxyManager.shared()
    private let extensionIdentifier = ServiceNames.filterBundleIdentifier
    private let endpointSecurityIdentifier = ServiceNames.endpointSecurityBundleIdentifier

    /// `clock` is the process's, from the app's composition root: uninstall's bounded wait for the extensions runs on it.
    init(clock: any WallClock) {
        pendingDeactivations = PendingRequests(clock: clock)
        super.init()
    }

    /// Learns what is already installed (after an app relaunch every step starts idle): the extension's state from macOS, whether
    /// the saved filter and DNS proxy configurations exist and are enabled, and the daemon's registration. Only idle steps change,
    /// so a request in flight is never overwritten.
    func refreshInstalledState() async {
        if extensionStep == .idle, let found = await extensionProperties(extensionIdentifier) {
            if found.isEnabled && !found.isUninstalling {
                extensionStep = .completed
            } else if found.isAwaitingUserApproval {
                extensionStep = .awaitingApproval
            }
        }
        if filterConfigurationStep == .idle {
            let enabled: Bool = await withCheckedContinuation { done in
                filterManager.loadFromPreferences { [filterManager] error in
                    done.resume(returning: error == nil && filterManager.providerConfiguration != nil && filterManager.isEnabled)
                }
            }
            if enabled { filterConfigurationStep = .completed }
        }
        if dnsProxyConfigurationStep == .idle {
            let enabled: Bool = await withCheckedContinuation { done in
                dnsProxyManager.loadFromPreferences { [dnsProxyManager] error in
                    done.resume(returning: error == nil && dnsProxyManager.providerProtocol != nil && dnsProxyManager.isEnabled)
                }
            }
            if enabled { dnsProxyConfigurationStep = .completed }
        }
        // An approval that is still pending can have been given since: look again. Other steps are requests in flight or finished.
        if daemonStep == .idle || daemonStep == .awaitingApproval,
            let found = DeploymentStep.daemon(SMAppService.daemon(plistName: ServiceNames.launchdPlistName).status)
        {
            daemonStep = found
        }
    }
    /// What the properties lookup reports, copied out of the non-Sendable OSSystemExtensionProperties.
    struct ExtensionState: Sendable { let isEnabled: Bool, isUninstalling: Bool, isAwaitingUserApproval: Bool }
    private var propertyLookups: [(request: OSSystemExtensionRequest, done: CheckedContinuation<ExtensionState?, Never>)] = []
    private func extensionProperties(_ identifier: String) async -> ExtensionState? {
        await withCheckedContinuation { done in
            let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: identifier, queue: .main)
            request.delegate = self
            propertyLookups.append((request, done))
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }
    /// Several versions can be listed (an old one waiting to be removed on restart): the enabled one wins.
    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard let index = propertyLookups.firstIndex(where: { $0.request === request }) else { return }
        let lookup = propertyLookups.remove(at: index)
        let chosen = properties.first { $0.isEnabled && !$0.isUninstalling } ?? properties.first
        lookup.done.resume(
            returning: chosen.map {
                ExtensionState(isEnabled: $0.isEnabled, isUninstalling: $0.isUninstalling, isAwaitingUserApproval: $0.isAwaitingUserApproval)
            })
    }

    func registerPolicyDaemon() throws {
        try requireSigningMetadata()
        let service = SMAppService.daemon(plistName: ServiceNames.launchdPlistName)
        try service.register()
        // register() returns without throwing while the user's approval is still pending: the step follows what macOS reports now.
        switch DeploymentStep.daemon(service.status) {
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
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: extensionIdentifier, queue: .main)
        request.delegate = self
        activation = request
        extensionStep = .requested
        status = "System extension activation requested."
        OSSystemExtensionManager.shared.submitRequest(request)
    }
    /// Explicit user action, like `activateFilter()`; independent of it. The filter and DNS proxy keep working without this extension.
    func activateEndpointSecurity() throws {
        try requireSigningMetadata()
        guard endpointSecurityActivation == nil else { return }
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: endpointSecurityIdentifier, queue: .main)
        request.delegate = self
        endpointSecurityActivation = request
        endpointSecurityStep = .requested
        endpointSecurityStatus = "Endpoint Security extension activation requested."
        OSSystemExtensionManager.shared.submitRequest(request)
    }
    private func requireSigningMetadata() throws {
        guard let team = Bundle.main.object(forInfoDictionaryKey: "OpenConnectionSigningTeam") as? String,
            team.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })
        else {
            throw NSError(
                domain: "OpenConnection.Deployment", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "A real signing team and eligible provisioning are required."])
        }
    }
    private func isEndpointSecurity(_ request: OSSystemExtensionRequest) -> Bool { request.identifier == endpointSecurityIdentifier }
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        if isEndpointSecurity(request) {
            endpointSecurityStep = .awaitingApproval
            endpointSecurityStatus = "Approve the Endpoint Security extension in System Settings (it also needs Full Disk Access)."
            return
        }
        extensionStep = .awaitingApproval
        status = "Approve the extension in macOS System Settings to continue."
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if let index = propertyLookups.firstIndex(where: { $0.request === request }) {
            propertyLookups.remove(at: index).done.resume(returning: nil)
            return
        }
        if let index = deactivations.firstIndex(where: { $0 === request }) {
            deactivations.remove(at: index)
            uninstallStatus = "Removing \(request.identifier) failed: \(error.localizedDescription)"
            pendingDeactivations.end(ObjectIdentifier(request))
            return
        }
        if isEndpointSecurity(request) {
            endpointSecurityActivation = nil
            endpointSecurityStep = .failed(error.localizedDescription)
            endpointSecurityStatus = "Endpoint Security activation failed: \(error.localizedDescription)"
            return
        }
        activation = nil
        extensionStep = .failed(error.localizedDescription)
        status = "Activation failed: \(error.localizedDescription)"
    }
    func request(
        _ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        // Only ever replace one of our own two extensions with a new version of the same extension.
        guard existing.bundleIdentifier == ext.bundleIdentifier, [extensionIdentifier, endpointSecurityIdentifier].contains(ext.bundleIdentifier),
            ext.bundleIdentifier == request.identifier
        else { return .cancel }
        return .replace
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if let index = propertyLookups.firstIndex(where: { $0.request === request }) {
            propertyLookups.remove(at: index).done.resume(returning: nil)
            return
        }
        if let index = deactivations.firstIndex(where: { $0 === request }) {
            deactivations.remove(at: index)
            if request.identifier == extensionIdentifier { extensionStep = .idle } else { endpointSecurityStep = .idle }
            uninstallStatus = result == .completed ? "Removed \(request.identifier)." : "Removal of \(request.identifier) completes after a restart."
            pendingDeactivations.end(ObjectIdentifier(request))
            return
        }
        if isEndpointSecurity(request) {
            endpointSecurityActivation = nil
            if result == .completed {
                endpointSecurityStep = .completed
                endpointSecurityStatus = "Endpoint Security extension activated. Runtime verification is still required."
            } else {
                endpointSecurityStep = .awaitingApproval
                endpointSecurityStatus = "macOS reports the Endpoint Security extension needs a restart before completion."
            }
            return
        }
        activation = nil
        guard result == .completed else {
            extensionStep = .awaitingApproval
            status = "macOS reports activation needs a restart before completion."
            return
        }
        extensionStep = .completed
        configureFilterAfterActivation()
        if let settings = dnsProxySettings {
            configureDNSProxy(settings)
        } else {
            dnsProxyConfigurationStep = .failed("no resolver settings supplied")
            dnsProxyStatus = "DNS proxy not configured: no resolver settings were supplied."
        }
    }

    private func configureFilterAfterActivation() {
        filterConfigurationStep = .requested
        filterManager.loadFromPreferences { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.filterConfigurationStep = .failed(error.localizedDescription)
                    self.status = "Filter configuration could not load: \(error.localizedDescription)"
                    return
                }
                let configuration = NEFilterProviderConfiguration()
                configuration.filterSockets = true
                configuration.filterPackets = false
                configuration.filterDataProviderBundleIdentifier = self.extensionIdentifier
                configuration.organization = "OpenConnection"
                self.filterManager.providerConfiguration = configuration
                self.filterManager.localizedDescription = "OpenConnection application firewall"
                self.filterManager.grade = .firewall
                self.filterManager.isEnabled = true
                self.filterManager.saveToPreferences { [weak self] error in
                    Task { @MainActor in
                        self?.filterConfigurationStep = error.map { .failed($0.localizedDescription) } ?? .completed
                        self?.status =
                            error.map { "Filter configuration failed: \($0.localizedDescription)" }
                            ?? "Filter configuration saved. Runtime verification is still required."
                    }
                }
            }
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
        dnsProxyManager.loadFromPreferences { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.dnsProxyConfigurationStep = .failed(error.localizedDescription)
                    self.dnsProxyStatus = "DNS proxy configuration could not load: \(error.localizedDescription)"
                    return
                }
                let proxyProtocol = NEDNSProxyProviderProtocol()
                proxyProtocol.providerBundleIdentifier = self.extensionIdentifier
                proxyProtocol.providerConfiguration = settings.providerConfiguration()
                self.dnsProxyManager.providerProtocol = proxyProtocol
                self.dnsProxyManager.localizedDescription = "OpenConnection DNS proxy"
                self.dnsProxyManager.isEnabled = true
                self.dnsProxyManager.saveToPreferences { [weak self] error in
                    Task { @MainActor in
                        self?.dnsProxyConfigurationStep = error.map { .failed($0.localizedDescription) } ?? .completed
                        self?.dnsProxyStatus =
                            error.map { "DNS proxy configuration failed: \($0.localizedDescription)" }
                            ?? "DNS proxy configuration saved. Runtime verification is still required."
                    }
                }
            }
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
    /// last, so no running filter is ever left without its service. macOS asks the user to approve removing an extension.
    func uninstallAll() async {
        uninstallStatus = "Removing the network filter and DNS proxy configurations…"
        let filterError = await removeConfiguration(filterManager)
        let dnsError = await removeConfiguration(dnsProxyManager)
        filterConfigurationStep = .idle
        dnsProxyConfigurationStep = .idle
        for identifier in [extensionIdentifier, endpointSecurityIdentifier] {
            let request = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: identifier, queue: .main)
            request.delegate = self
            deactivations.append(request)
            pendingDeactivations.begin(ObjectIdentifier(request))
            OSSystemExtensionManager.shared.submitRequest(request)
        }
        // The daemon goes away only after every extension has answered (completed or failed). Approval can take as long as the user needs.
        uninstallStatus = "Waiting for macOS to remove the extensions (approve it if asked)…"
        let extensionsAnswered = await pendingDeactivations.waitUntilEmpty(limit: Self.deactivationWaitLimit)
        var daemonError: String?
        if extensionsAnswered {
            do { try await SMAppService.daemon(plistName: ServiceNames.launchdPlistName).unregister() } catch { daemonError = error.localizedDescription }
            daemonStep = .idle
        } else {
            daemonError = "left registered because macOS has not finished removing the extensions; run Uninstall again after approving"
        }
        let problems = [filterError.map { "filter: \($0)" }, dnsError.map { "DNS proxy: \($0)" }, daemonError.map { "daemon: \($0)" }].compactMap { $0 }
        uninstallStatus =
            problems.isEmpty
            ? "Configurations removed, extensions removed or scheduled for removal, daemon unregistered."
            : "Uninstall finished with problems — " + problems.joined(separator: "; ")
    }
    private func removeConfiguration(_ manager: NEFilterManager) async -> String? {
        await withCheckedContinuation { continuation in
            manager.loadFromPreferences { error in
                if let error {
                    continuation.resume(returning: error.localizedDescription)
                    return
                }
                guard manager.providerConfiguration != nil else {
                    continuation.resume(returning: nil)
                    return
                }
                manager.removeFromPreferences { error in
                    guard let error else {
                        continuation.resume(returning: nil)
                        return
                    }
                    manager.loadFromPreferences { _ in continuation.resume(returning: manager.providerConfiguration == nil ? nil : error.localizedDescription) }
                }
            }
        }
    }
    private func removeConfiguration(_ manager: NEDNSProxyManager) async -> String? {
        await withCheckedContinuation { continuation in
            manager.loadFromPreferences { error in
                if let error {
                    continuation.resume(returning: error.localizedDescription)
                    return
                }
                guard manager.providerProtocol != nil else {
                    continuation.resume(returning: nil)
                    return
                }
                manager.removeFromPreferences { error in
                    guard let error else {
                        continuation.resume(returning: nil)
                        return
                    }
                    // A configuration that was never saved reports "does not exist" here; gone is what uninstall wants.
                    manager.loadFromPreferences { _ in continuation.resume(returning: manager.providerProtocol == nil ? nil : error.localizedDescription) }
                }
            }
        }
    }

    /// Disables (without removing) the saved DNS proxy configuration, e.g. after the user turns the proxy off.
    func disableDNSProxy() {
        onProxySettings?(nil)
        dnsProxyManager.loadFromPreferences { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.dnsProxyStatus = "DNS proxy configuration could not load: \(error.localizedDescription)"
                    return
                }
                self.dnsProxyManager.isEnabled = false
                self.dnsProxyManager.saveToPreferences { [weak self] error in
                    Task { @MainActor in
                        self?.dnsProxyConfigurationStep = error.map { .failed($0.localizedDescription) } ?? .idle
                        self?.dnsProxyStatus = error.map { "DNS proxy could not be disabled: \($0.localizedDescription)" } ?? "DNS proxy disabled."
                    }
                }
            }
        }
    }
}
