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
///
/// Every request has a queue of its own. macOS asks for the administrator's password on the request's queue and blocks it until the user has
/// answered: on the main queue the whole app stood still that long, the menu bar item included, and still said "Protected" with the filter off.
@MainActor final class SystemExtensionManagerService: NSObject, SystemExtensionService {
    weak var delegate: (any SystemExtensionServiceDelegate)?
    private let send: (OSSystemExtensionRequest) -> Void
    private var submitted: [ObjectIdentifier: (request: SystemExtensionRequest, system: OSSystemExtensionRequest)] = [:]
    private var propertyLookups: [ObjectIdentifier: (request: OSSystemExtensionRequest, done: CheckedContinuation<[ExtensionState]?, Never>)] = [:]

    init(send: @escaping (OSSystemExtensionRequest) -> Void = { OSSystemExtensionManager.shared.submitRequest($0) }) {
        self.send = send
    }

    func submit(_ request: SystemExtensionRequest) {
        let system: OSSystemExtensionRequest
        switch request.kind {
        case .activation: system = .activationRequest(forExtensionWithIdentifier: request.identifier, queue: Self.requestQueue())
        case .deactivation: system = .deactivationRequest(forExtensionWithIdentifier: request.identifier, queue: Self.requestQueue())
        }
        system.delegate = self
        submitted[ObjectIdentifier(system)] = (request, system)
        send(system)
    }

    func installedStates(ofExtension identifier: String) async -> [ExtensionState]? {
        await withCheckedContinuation { done in
            let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: identifier, queue: Self.requestQueue())
            request.delegate = self
            propertyLookups[ObjectIdentifier(request)] = (request, done)
            send(request)
        }
    }

    func bundledVersion(ofExtension identifier: String) -> String? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions/\(identifier).systemextension", isDirectory: true)
        return Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    private static func requestQueue() -> DispatchQueue { DispatchQueue(label: "local.openconnection.system-extension-request") }

    /// Ends the lookup that was waiting for the request `id`. False when `id` is no lookup.
    @discardableResult private func endLookup(_ id: ObjectIdentifier, with states: [ExtensionState]?) -> Bool {
        guard let lookup = propertyLookups.removeValue(forKey: id) else { return false }
        lookup.done.resume(returning: states)
        return true
    }
}

/// The system's answers, each on its request's own queue. They reach the main queue in the order the system gave them.
extension SystemExtensionManagerService: OSSystemExtensionRequestDelegate {
    nonisolated func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let id = ObjectIdentifier(request)
        let states = properties.map {
            ExtensionState(
                isEnabled: $0.isEnabled, isUninstalling: $0.isUninstalling, isAwaitingUserApproval: $0.isAwaitingUserApproval, version: $0.bundleVersion)
        }
        DispatchQueue.main.async { self.endLookup(id, with: states) }
    }
    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        let id = ObjectIdentifier(request)
        DispatchQueue.main.async {
            guard let known = self.submitted[id]?.request else { return }
            self.delegate?.systemExtensionNeedsUserApproval(known)
        }
    }
    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let id = ObjectIdentifier(request)
        DispatchQueue.main.async {
            if self.endLookup(id, with: nil) { return }
            guard let known = self.submitted.removeValue(forKey: id)?.request else { return }
            self.delegate?.systemExtension(known, didFailWithMessage: errorText(error))
        }
    }
    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        let id = ObjectIdentifier(request)
        DispatchQueue.main.async {
            if self.endLookup(id, with: nil) { return }
            guard let known = self.submitted.removeValue(forKey: id)?.request else { return }
            self.delegate?.systemExtension(known, didFinishWith: result == .completed ? .completed : .needsRestart)
        }
    }
    /// The system waits for this answer, so the request's queue waits for the main one. The main queue never waits for a request's queue.
    nonisolated func request(
        _ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        let id = ObjectIdentifier(request)
        let (installed, replacement) = (existing.bundleIdentifier, ext.bundleIdentifier)
        let decision = DispatchQueue.main.sync {
            MainActor.assumeIsolated { self.decision(for: id, replacing: installed, with: replacement) }
        }
        return decision == .replace ? .replace : .cancel
    }
    private func decision(for id: ObjectIdentifier, replacing existing: String, with replacement: String) -> ReplacementDecision {
        guard let known = submitted[id]?.request, let delegate else { return .cancel }
        return delegate.systemExtension(known, replacing: existing, with: replacement)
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

/// `completing` for the removal of a saved configuration: one that is not there counts as removed.
@MainActor private func removing(_ operation: (@escaping @Sendable (Error?) -> Void) -> Void) async throws {
    do { try await completing(operation) } catch  where saysNothingIsSaved(error) {}
}
/// Whether the Network Extension managers refused a removal because no configuration is saved. They answer "configuration does not exist" with their
/// number for an invalid one, and still show a provider afterwards, so what a manager holds does not tell (macOS 27.3).
func saysNothingIsSaved(_ error: any Error) -> Bool {
    let error = error as NSError
    return [NEFilterErrorDomain, NEDNSProxyErrorDomain].contains(error.domain) && error.code == NEDNSProxyManagerError.configurationInvalid.rawValue
}

/// `NEFilterManager.shared()`.
@MainActor final class NetworkExtensionFilterStore: FilterConfigurationStore {
    private let manager = NEFilterManager.shared()

    var isConfigured: Bool { manager.providerConfiguration != nil }
    var isEnabled: Bool { manager.isEnabled }

    func load() async throws { try await completing { manager.loadFromPreferences(completionHandler: $0) } }
    func remove() async throws { try await removing { manager.removeFromPreferences(completionHandler: $0) } }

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
    func remove() async throws { try await removing { manager.removeFromPreferences(completionHandler: $0) } }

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

    func register() throws { try service.register() }
    func rememberRegisteredJob() { UserDefaults.standard.set(job, forKey: Self.registeredJob) }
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
