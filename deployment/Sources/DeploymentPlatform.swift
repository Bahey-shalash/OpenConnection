import Clocks
import Foundation
import NetworkExtension
import OpenConnectionKit
import PolicyWire
import ServiceManagement
import SystemExtensions

// The adapters of the ports in `DeploymentPorts.swift`, the one place the deployment calls the platform (DIP-DEP-02): each wraps one system
// object and holds no decision. They are the code `DeploymentController.live(clock:)` hands the controller. Nothing here can run without a
// signed build on a real Mac, so a unit test builds only the pure mapping (`providerConfiguration(for:)`, `providerProtocol(for:)`) and the
// controller's tests use fakes.

extension DeploymentController {
    /// The controller on the real system: macOS's system-extension manager, the Network Extension managers, `SMAppService` and the main bundle.
    static func live(clock: any WallClock) -> DeploymentController {
        DeploymentController(
            clock: clock, systemExtensions: SystemExtensionManagerService(), filterConfiguration: NetworkExtensionFilterStore(),
            dnsProxyConfiguration: NetworkExtensionDNSProxyStore(), daemon: ServiceManagementDaemon(),
            loginItem: ServiceManagementLoginItem(), signingMetadata: BundleSigningMetadata())
    }
}

/// `OSSystemExtensionManager.shared`. It turns the controller's requests into `OSSystemExtensionRequest`s and the system's answers back into the
/// delegate's calls, and keeps each request until it has ended.
@MainActor final class SystemExtensionManagerService: NSObject, SystemExtensionService, @preconcurrency OSSystemExtensionRequestDelegate {
    weak var delegate: (any SystemExtensionServiceDelegate)?
    private var submitted: [ObjectIdentifier: (request: SystemExtensionRequest, system: OSSystemExtensionRequest)] = [:]
    private var propertyLookups: [(request: OSSystemExtensionRequest, done: CheckedContinuation<[ExtensionState]?, Never>)] = []

    func submit(_ request: SystemExtensionRequest) {
        let system: OSSystemExtensionRequest
        switch request.kind {
        case .activation: system = .activationRequest(forExtensionWithIdentifier: request.identifier, queue: .main)
        case .deactivation: system = .deactivationRequest(forExtensionWithIdentifier: request.identifier, queue: .main)
        }
        system.delegate = self
        submitted[ObjectIdentifier(system)] = (request, system)
        OSSystemExtensionManager.shared.submitRequest(system)
    }

    func installedStates(ofExtension identifier: String) async -> [ExtensionState]? {
        await withCheckedContinuation { done in
            let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: identifier, queue: .main)
            request.delegate = self
            propertyLookups.append((request, done))
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    func bundledVersion(ofExtension identifier: String) -> String? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions/\(identifier).systemextension", isDirectory: true)
        return Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    /// The lookup that was waiting for `request`, taken out of the list.
    private func takeLookup(_ request: OSSystemExtensionRequest) -> CheckedContinuation<[ExtensionState]?, Never>? {
        guard let index = propertyLookups.firstIndex(where: { $0.request === request }) else { return nil }
        return propertyLookups.remove(at: index).done
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        takeLookup(request)?.resume(
            returning: properties.map {
                ExtensionState(
                    isEnabled: $0.isEnabled, isUninstalling: $0.isUninstalling, isAwaitingUserApproval: $0.isAwaitingUserApproval, version: $0.bundleVersion)
            })
    }
    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        guard let known = submitted[ObjectIdentifier(request)]?.request else { return }
        delegate?.systemExtensionNeedsUserApproval(known)
    }
    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if let lookup = takeLookup(request) {
            lookup.resume(returning: nil)
            return
        }
        guard let known = submitted.removeValue(forKey: ObjectIdentifier(request))?.request else { return }
        delegate?.systemExtension(known, didFailWithMessage: errorText(error))
    }
    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if let lookup = takeLookup(request) {
            lookup.resume(returning: nil)
            return
        }
        guard let known = submitted.removeValue(forKey: ObjectIdentifier(request))?.request else { return }
        delegate?.systemExtension(known, didFinishWith: result == .completed ? .completed : .needsRestart)
    }
    func request(
        _ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        guard let known = submitted[ObjectIdentifier(request)]?.request, let delegate else { return .cancel }
        switch delegate.systemExtension(known, replacing: existing.bundleIdentifier, with: ext.bundleIdentifier) {
        case .replace: return .replace
        case .cancel: return .cancel
        }
    }
}

/// Runs one of the Network Extension managers' completion-handler calls and returns when its handler has been called, throwing the error it
/// reports.
@MainActor private func completing(_ operation: (@escaping @Sendable (Error?) -> Void) -> Void) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        operation { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
    }
}

/// `NEFilterManager.shared()`.
@MainActor final class NetworkExtensionFilterStore: FilterConfigurationStore {
    private let manager = NEFilterManager.shared()

    var isConfigured: Bool { manager.providerConfiguration != nil }
    var isEnabled: Bool { manager.isEnabled }

    func load() async throws { try await completing { manager.loadFromPreferences(completionHandler: $0) } }
    func remove() async throws { try await completing { manager.removeFromPreferences(completionHandler: $0) } }

    func saveEnabled(_ configuration: FilterConfiguration) async throws {
        manager.providerConfiguration = Self.providerConfiguration(for: configuration)
        manager.localizedDescription = configuration.description
        manager.grade = .firewall
        manager.isEnabled = true
        try await completing { manager.saveToPreferences(completionHandler: $0) }
    }

    func saveDisabled() async throws {
        manager.isEnabled = false
        try await completing { manager.saveToPreferences(completionHandler: $0) }
    }

    /// What the manager's `providerConfiguration` holds for `configuration`.
    static func providerConfiguration(for configuration: FilterConfiguration) -> NEFilterProviderConfiguration {
        let provider = NEFilterProviderConfiguration()
        provider.filterSockets = configuration.filterSockets
        provider.filterPackets = configuration.filterPackets
        provider.filterDataProviderBundleIdentifier = configuration.providerBundleIdentifier
        provider.organization = configuration.organization
        return provider
    }
}

/// `NEDNSProxyManager.shared()`.
@MainActor final class NetworkExtensionDNSProxyStore: DNSProxyConfigurationStore {
    private let manager = NEDNSProxyManager.shared()

    var isConfigured: Bool { manager.providerProtocol != nil }
    var isEnabled: Bool { manager.isEnabled }

    func load() async throws { try await completing { manager.loadFromPreferences(completionHandler: $0) } }
    func remove() async throws { try await completing { manager.removeFromPreferences(completionHandler: $0) } }

    func saveEnabled(_ configuration: DNSProxyConfiguration) async throws {
        manager.providerProtocol = Self.providerProtocol(for: configuration)
        manager.localizedDescription = configuration.description
        manager.isEnabled = true
        try await completing { manager.saveToPreferences(completionHandler: $0) }
    }

    func saveDisabled() async throws {
        manager.isEnabled = false
        try await completing { manager.saveToPreferences(completionHandler: $0) }
    }

    /// What the manager's `providerProtocol` holds for `configuration`.
    static func providerProtocol(for configuration: DNSProxyConfiguration) -> NEDNSProxyProviderProtocol {
        let provider = NEDNSProxyProviderProtocol()
        provider.providerBundleIdentifier = configuration.providerBundleIdentifier
        provider.providerConfiguration = configuration.providerConfiguration
        return provider
    }
}

/// `SMAppService.daemon(plistName:)` for the policy daemon's launchd job.
@MainActor final class ServiceManagementDaemon: DaemonRegistration {
    private var service: SMAppService { SMAppService.daemon(plistName: ServiceNames.launchdPlistName) }

    /// The preference with the description the job was last registered from.
    private static let registeredJob = "registeredServiceJob"
    private static let renewal = "serviceJobIsBeingRenewed"
    private var job: Data? {
        try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchDaemons/" + ServiceNames.launchdPlistName))
    }

    var step: DeploymentStep? { DeploymentStep.registration(service.status) }
    var isBeingRenewed: Bool {
        get { UserDefaults.standard.bool(forKey: Self.renewal) }
        set { newValue ? UserDefaults.standard.set(true, forKey: Self.renewal) : UserDefaults.standard.removeObject(forKey: Self.renewal) }
    }
    var isOutdated: Bool { job.map { $0 != UserDefaults.standard.data(forKey: Self.registeredJob) } ?? false }

    func register() throws {
        try service.register()
        UserDefaults.standard.set(job, forKey: Self.registeredJob)
    }
    func unregister() async throws { try await service.unregister() }
}

/// `SMAppService.mainApp`.
@MainActor final class ServiceManagementLoginItem: LoginItemRegistration {
    var step: DeploymentStep? { DeploymentStep.registration(SMAppService.mainApp.status) }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() async throws { try await SMAppService.mainApp.unregister() }
}

/// The main bundle's Info.plist.
struct BundleSigningMetadata: SigningMetadata {
    var team: String? { Bundle.main.object(forInfoDictionaryKey: "OpenConnectionSigningTeam") as? String }
}
