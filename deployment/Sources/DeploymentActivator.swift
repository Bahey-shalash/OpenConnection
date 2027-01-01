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
    private let runningProxySettings: @MainActor () -> String?
    private var controllerChanges: AnyCancellable?
    private var lastPublish: Task<Void, Never>?
    var onStateChange: (@MainActor () -> Void)?
    /// `activeProfile` returns the id of the profile that is active now (the service's `activeProfileID`), or nil.
    /// `publishProxySettings` receives the proxy's settings as JSON text (nil when disabled), stores them with the service settings
    /// (`AppSettings.dnsProxy`, which is where the proxy extension reads them) and returns once the service has them.
    /// `publishedProxySettings` returns what is stored there now, and `runningProxySettings` the fingerprint of the settings the proxy says it
    /// runs with, or nil while no proxy has said so.
    init(
        controller: DeploymentController, dnsSettings: @escaping @MainActor () -> DNSSettings, activeProfile: @escaping @MainActor () -> String? = { nil },
        publishProxySettings: @escaping @MainActor (String?) async -> Void = { _ in },
        publishedProxySettings: @escaping @MainActor () -> String? = { nil },
        runningProxySettings: @escaping @MainActor () -> String? = { nil }, waitLimit: TimeInterval = 20,
        clock: any WallClock
    ) {
        self.controller = controller
        self.clock = clock
        self.dnsSettings = dnsSettings
        self.activeProfile = activeProfile
        self.waitLimit = waitLimit
        self.publishProxySettings = publishProxySettings
        self.publishedProxySettings = publishedProxySettings
        self.runningProxySettings = runningProxySettings
        // `objectWillChange` comes before the new value is stored, so the state is read in a later turn of the main actor.
        controllerChanges = controller.objectWillChange.sink { [weak self] in
            Task { @MainActor in self?.onStateChange?() }
        }
        controller.onProxySettings = { [weak self] settings in
            // Never let an encoding failure clear the stored settings: the proxy would fall back to plain system DNS.
            guard let settings else {
                self?.publishInOrder(nil, onlyChanged: true)
                return
            }
            guard let json = Self.json(settings) else { return }
            self?.publishInOrder(json, onlyChanged: true)
        }
    }
    /// Publishes after everything handed over before has been stored. Separate tasks could finish in either order, and the service would
    /// keep the older settings.
    private func publishInOrder(_ json: String?, onlyChanged: Bool = false) {
        let previous = lastPublish
        lastPublish = Task { [publishProxySettings, publishedProxySettings] in
            await previous?.value
            if onlyChanged, publishedProxySettings() == json { return }
            await publishProxySettings(json)
        }
    }

    /// The proxy dictionary as compact JSON text with sorted keys, so unchanged settings produce the same text.
    static func json(_ settings: DNSProxySettings) -> String? {
        (try? settings.jsonData()).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Call when the active profile changes (profile switch, automatic profile switching), so that a proxy configured later starts with it.
    func activeProfileDidChange(_ id: String?) { controller.applyDNSActiveProfile(id) }
    /// The settings the proxy should run with now, or nil while it is off or the user's settings are not valid.
    private var wantedSettings: DNSProxySettings? {
        guard controller.dnsProxyConfigurationStep == .completed else { return nil }
        return try? DNSProxySettings(appSettings: dnsSettings(), activeProfile: activeProfile())
    }
    /// The proxy itself said so. That the settings were sent to the service does not prove that it, or the proxy, took them.
    var dnsSettingsAreApplied: Bool { wantedSettings?.fingerprint.map { $0 == runningProxySettings() } ?? false }
    func applyDNSSettings() async -> Bool {
        guard let settings = wantedSettings, let wanted = settings.fingerprint else { return false }
        let stored = publishedProxySettings().flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let isStored = (try? DNSProxySettings(dictionary: stored))?.fingerprint == wanted
        // Stored, and the proxy runs them or has not said yet: nothing to send. One that says it runs others may never have been given them,
        // because the service did not take them the last time.
        if isStored, runningProxySettings().map({ $0 == wanted }) ?? true { return true }
        controller.dnsProxySettings = settings
        // The running proxy fetches them within two seconds. Saving its configuration as well would do nothing: macOS does not start it again.
        publishInOrder(Self.json(settings))
        await lastPublish?.value
        return true
    }
    func openApprovalSettings() { SMAppService.openSystemSettingsLoginItems() }

    func state(of component: ActivationComponent) -> ActivationState {
        switch component {
        case .filterExtension: return extensionPart(controller.filterConfigurationStep)
        case .dnsProxy: return dnsProxyPart
        case .policyDaemon: return Self.map(controller.daemonStep)
        }
    }

    /// The network filter and the DNS proxy live in one extension. While that is on this Mac, one without its configuration is turned off, not gone:
    /// after an uninstall macOS did not finish, "Not installed" would be untrue.
    private func extensionPart(_ configuration: DeploymentStep) -> ActivationState {
        guard controller.extensionStep == .completed else { return Self.map(controller.extensionStep) }
        return configuration == .idle ? .turnedOff : Self.map(configuration)
    }

    /// Said of a DNS proxy the person had turned on. Turning it off here takes its stored settings away, so theirs are still there.
    static let displacedProxy = """
        Another app's DNS proxy, for example of a VPN, has taken its place, or it was switched off in System Settings. macOS runs one DNS proxy at a time.
        """
    private var dnsProxyPart: ActivationState {
        let part = extensionPart(controller.dnsProxyConfigurationStep)
        guard part == .turnedOff, controller.dnsProxyIsSwitchedOff, publishedProxySettings() != nil else { return part }
        return .unavailable(tr(Self.displacedProxy))
    }

    func activate(_ component: ActivationComponent) async -> ActivationState {
        do {
            switch component {
            case .policyDaemon: try controller.registerPolicyDaemon()
            case .filterExtension, .dnsProxy:
                if component == .dnsProxy {
                    // Never fall back to a built-in resolver: the user's enabled DNS settings must name a valid one.
                    do { controller.dnsProxySettings = try DNSProxySettings(appSettings: dnsSettings(), activeProfile: activeProfile()) } catch {
                        return .failed(Self.text(error, problems: dnsSettings().problems()))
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

    func restart(_ component: ActivationComponent) async -> ActivationState {
        switch component {
        case .policyDaemon:
            do { try await controller.restartPolicyDaemon() } catch { return .failed(errorText(error)) }
            return state(of: component)
        case .filterExtension:
            await controller.restartFilter()
            return state(of: component)
        case .dnsProxy:
            await controller.stopDNSProxyForRestart()
            return await activate(component)
        }
    }

    func deactivate(_ component: ActivationComponent) async -> ActivationState {
        switch component {
        case .dnsProxy:
            controller.disableDNSProxy()
            return controller.extensionStep == .completed ? .turnedOff : .notInstalled
        case .filterExtension:
            return await controller.disableFilter().map(ActivationState.failed) ?? state(of: component)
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
        let isAllowedNow = await controller.refreshInstalledState()
        await controller.renewOutdatedDaemon()
        await controller.replaceOutdatedFilter()
        guard isAllowedNow else { return }
        // The app was quit while the setup waited for the person, and they have allowed it since: finish what they asked for.
        for part in [ActivationComponent.filterExtension, .dnsProxy] where state(of: part) == .turnedOff { _ = await activate(part) }
    }
    func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String {
        await controller.uninstallAll(beforeServiceLeaves: beforeServiceLeaves)
        return controller.uninstallStatus
    }

    /// The settings page's own words for it, where the conversion has none.
    private static func text(_ error: any Error, problems: [String]) -> String {
        switch error as? DNSSettingsConversionError {
        case .invalidResolver(let name)?: tr("The DNS server %@ cannot be used as it is set up. Check it in Settings, under DNS.", name)
        case .invalidException(let name)?: tr("The DNS exception %@ is not valid. Remove it in Settings, under DNS.", name)
        case nil: problems.first ?? errorText(error)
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
