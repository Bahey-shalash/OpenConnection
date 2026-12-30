import Clocks
import Combine
import DNSProxyCore
import Foundation
import DNSResolver
import OpenConnectionKit
import ServiceManagement

/// Adapter that lets the app's `ActivationModel` drive `DeploymentController`. It is not constructed or wired
/// by this folder: the application must create it (inside an explicit user action path) and pass it as
/// `AppGraph.live(activatorFactory:)`. At launch it only reads the installed state and replaces an
/// outdated filter. An unsigned build refuses via the controller's signing-metadata check.
///
/// The filter and the DNS proxy live in one system extension, so activating either component requests that
/// extension; the DNS proxy additionally needs resolver settings, supplied by `dnsSettings`.
@MainActor final class DeploymentActivator: SystemExtensionActivating {
    private let controller: DeploymentController
    private let dnsSettings: @MainActor () -> DNSSettings
    private let activeProfile: @MainActor () -> String?
    private let waitLimit: TimeInterval
    private let clock: any WallClock
    private let publishProxySettings: @MainActor (String?) async -> Void
    private let publishedProxySettings: @MainActor () -> String?
    private var controllerChanges: AnyCancellable?
    private var lastPublish: Task<Void, Never>?
    var onStateChange: (@MainActor () -> Void)?
    /// `activeProfile` returns the id of the profile that is active now (the service's `activeProfileID`), or nil.
    /// `publishProxySettings` receives the proxy's settings as JSON text (nil when disabled), stores them with the service settings
    /// (`AppSettings.dnsProxy`, which is where the proxy extension reads them) and returns once the service has them.
    /// `publishedProxySettings` returns what is stored there now.
    init(
        controller: DeploymentController, dnsSettings: @escaping @MainActor () -> DNSSettings, activeProfile: @escaping @MainActor () -> String? = { nil },
        publishProxySettings: @escaping @MainActor (String?) async -> Void = { _ in },
        publishedProxySettings: @escaping @MainActor () -> String? = { nil }, waitLimit: TimeInterval = 20,
        clock: any WallClock
    ) {
        self.controller = controller
        self.clock = clock
        self.dnsSettings = dnsSettings
        self.activeProfile = activeProfile
        self.waitLimit = waitLimit
        self.publishProxySettings = publishProxySettings
        self.publishedProxySettings = publishedProxySettings
        // `objectWillChange` comes before the new value is stored, so the state is read in a later turn of the main actor.
        controllerChanges = controller.objectWillChange.sink { [weak self] in
            Task { @MainActor in self?.onStateChange?() }
        }
        controller.onProxySettings = { [weak self] settings in
            // Never let an encoding failure clear the stored settings: the proxy would fall back to plain system DNS.
            guard let settings else {
                self?.publishInOrder(nil)
                return
            }
            guard let json = Self.json(settings) else { return }
            self?.publishInOrder(json)
        }
    }
    /// Publishes after everything handed over before has been stored. Separate tasks could finish in either order, and the service would
    /// keep the older settings.
    private func publishInOrder(_ json: String?) {
        let previous = lastPublish
        lastPublish = Task { [publishProxySettings] in
            await previous?.value
            await publishProxySettings(json)
        }
    }

    /// The proxy dictionary as compact JSON text with sorted keys, so unchanged settings produce the same text.
    static func json(_ settings: DNSProxySettings) -> String? {
        (try? settings.jsonData()).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Call when the active profile changes (profile switch, automatic profile switching). Saves the proxy settings
    /// again with the new `activeProfile`, so the OS restarts the DNS proxy with the profile's exceptions and resolver.
    /// A no-op until the proxy has been configured, and when the profile did not change.
    func activeProfileDidChange(_ id: String?) { controller.applyDNSActiveProfile(id) }
    /// The settings the proxy would get now, as stored for it, or nil while the user's settings are not valid. The profile is the stored one: the
    /// proxy asks the service for the active profile itself, so a profile switch alone is no reason to start it again.
    private func proxySettingsToStore(like published: String?) -> String? {
        let stored = published.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        return (try? DNSProxySettings(appSettings: dnsSettings(), activeProfile: stored?["activeProfile"] as? String)).flatMap(Self.json)
    }
    var dnsSettingsAreApplied: Bool {
        guard controller.dnsProxyConfigurationStep == .completed, let published = publishedProxySettings() else { return false }
        return proxySettingsToStore(like: published) == published
    }
    func applyDNSSettings() async {
        guard controller.dnsProxyConfigurationStep == .completed, !dnsSettingsAreApplied,
            let settings = try? DNSProxySettings(appSettings: dnsSettings(), activeProfile: activeProfile())
        else { return }
        controller.dnsProxySettings = settings
        // Stored first: saving the configuration makes macOS start the proxy again, and it asks the service for its settings then.
        publishInOrder(Self.json(settings))
        await lastPublish?.value
        // Turned off, or given newer settings, while the service stored these.
        guard controller.dnsProxyConfigurationStep == .completed, controller.dnsProxySettings == settings else { return }
        controller.configureDNSProxy(settings)
        await controller.dnsProxySave?.value
    }
    func openApprovalSettings() { SMAppService.openSystemSettingsLoginItems() }

    func state(of component: ActivationComponent) -> ActivationState {
        switch component {
        case .filterExtension: return extensionPart(controller.filterConfigurationStep)
        case .dnsProxy: return extensionPart(controller.dnsProxyConfigurationStep)
        case .policyDaemon: return Self.map(controller.daemonStep)
        // No activation path exists: the extension needs Apple's Endpoint Security entitlement, which this project does not hold.
        case .endpointSecurity: return .unavailable(EndpointSecurityAvailability.reason(appBundle: Bundle.main.bundleURL))
        }
    }

    /// The network filter and the DNS proxy live in one extension. While that is on this Mac, one without its configuration is turned off, not gone:
    /// after an uninstall macOS did not finish, "Not installed" would be untrue.
    private func extensionPart(_ configuration: DeploymentStep) -> ActivationState {
        guard controller.extensionStep == .completed else { return Self.map(controller.extensionStep) }
        return configuration == .idle ? .turnedOff : Self.map(configuration)
    }

    func activate(_ component: ActivationComponent) async -> ActivationState {
        do {
            switch component {
            case .policyDaemon: try controller.registerPolicyDaemon()
            case .endpointSecurity: return state(of: component)
            case .filterExtension, .dnsProxy:
                if component == .dnsProxy {
                    // Never fall back to a built-in resolver: the user's enabled DNS settings must name a valid one.
                    do { controller.dnsProxySettings = try DNSProxySettings(appSettings: dnsSettings(), activeProfile: activeProfile()) } catch {
                        return .failed(Self.text(error))
                    }
                    // The proxy fetches its settings from the service when it starts, which saving the configuration triggers: store them first.
                    if let settings = controller.dnsProxySettings {
                        publishInOrder(Self.json(settings))
                        await lastPublish?.value
                    }
                }
                if controller.extensionStep == .completed {
                    if component == .dnsProxy, let settings = controller.dnsProxySettings { controller.configureDNSProxy(settings) }
                    if component == .filterExtension, controller.filterConfigurationStep != .completed { controller.configureFilter() }
                } else {
                    try controller.activateFilter()
                }
            }
        } catch { return .failed(errorText(error)) }
        // Poll the controller's published progress; approval can take arbitrarily long, so stop waiting there.
        let deadline = clock.uptime() + waitLimit
        while clock.uptime() < deadline {
            try? await clock.sleep(for: 0.25)
            let current = state(of: component)
            if current != .requested { return current }
        }
        return state(of: component)
    }

    func deactivate(_ component: ActivationComponent) async -> ActivationState {
        switch component {
        case .dnsProxy:
            controller.disableDNSProxy()
            return controller.extensionStep == .completed ? .turnedOff : .notInstalled
        default: return .failed(tr("Use Uninstall OpenConnection below. It removes the parts in a safe order."))
        }
    }
    var loginStart: LoginStart {
        switch controller.loginItemStep {
        case .completed?: .on
        case .awaitingApproval?: .awaitingUserApproval
        default: .off
        }
    }
    func setOpensAtLogin(_ opens: Bool) async throws { try await controller.setOpensAtLogin(opens) }
    func refreshState() async {
        await controller.refreshInstalledState()
        await controller.replaceOutdatedFilter()
    }
    func uninstallAll() async -> String {
        await controller.uninstallAll()
        return controller.uninstallStatus
    }

    private static func text(_ error: any Error) -> String {
        switch error as? DNSSettingsConversionError {
        case .invalidResolver(let name)?: tr("The DNS server %@ cannot be used as it is set up. Check it in Settings, under DNS.", name)
        case .invalidException(let name)?: tr("The DNS exception %@ is not valid. Remove it in Settings, under DNS.", name)
        case nil: errorText(error)
        }
    }

    private static func map(_ step: DeploymentStep) -> ActivationState {
        switch step {
        case .idle: .notInstalled
        case .requested: .requested
        case .awaitingApproval: .awaitingUserApproval
        case .completed: .active
        case .failed(let message): .failed(message)
        }
    }
}
