import Foundation
import PolicyWire
import Testing

@testable import DNSSettingsConversion

// In-memory ports for `DeploymentControllerTests`. They share one `DeploymentCallLog`, so a test sees the order of calls across ports, which is
// where the uninstall order lives. Nothing here calls the system.

/// An error whose `localizedDescription` is `message`, the text the controller shows.
struct FakeFailure: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// The calls the fakes received, in order, as short sentences (`filter.load`, `submit deactivation filter`, `daemon.unregister`).
@MainActor final class DeploymentCallLog {
    private(set) var entries: [String] = []

    func record(_ entry: String) { entries.append(entry) }
    func count(of entry: String) -> Int { entries.filter { $0 == entry }.count }
    func index(of entry: String) -> Int? { entries.firstIndex(of: entry) }
    func contains(_ entry: String) -> Bool { entries.contains(entry) }
}

/// A system-extension service that records submissions and answers only when the test says so, through the delegate the controller installed.
@MainActor final class FakeSystemExtensionService: SystemExtensionService {
    weak var delegate: (any SystemExtensionServiceDelegate)?
    private let log: DeploymentCallLog
    private(set) var submitted: [SystemExtensionRequest] = []
    /// What a lookup of each extension answers: a missing entry is a lookup that failed.
    var installed: [String: [ExtensionState]] = [:]
    /// The version of each extension inside the app; none by default.
    var bundled: [String: String] = [:]
    private(set) var lookups: [String] = []
    /// When set, every request is answered with this outcome before `submit` returns, as the fastest possible system would.
    var answerOnSubmit: SystemExtensionOutcome?

    init(log: DeploymentCallLog) { self.log = log }

    func submit(_ request: SystemExtensionRequest) {
        submitted.append(request)
        log.record("submit \(request.kind == .activation ? "activation" : "deactivation") \(Self.role(of: request.identifier))")
        if let answerOnSubmit { delegate?.systemExtension(request, didFinishWith: answerOnSubmit) }
    }

    func installedStates(ofExtension identifier: String) async -> [ExtensionState]? {
        lookups.append(identifier)
        log.record("lookup \(Self.role(of: identifier))")
        return installed[identifier]
    }

    func bundledVersion(ofExtension identifier: String) -> String? { bundled[identifier] }

    /// The requests of one kind for one extension, oldest first.
    func requests(_ kind: SystemExtensionRequest.Kind, _ identifier: String) -> [SystemExtensionRequest] {
        submitted.filter { $0.kind == kind && $0.identifier == identifier }
    }

    func needsUserApproval(_ request: SystemExtensionRequest) { delegate?.systemExtensionNeedsUserApproval(request) }
    func fail(_ request: SystemExtensionRequest, _ message: String) { delegate?.systemExtension(request, didFailWithMessage: message) }
    func finish(_ request: SystemExtensionRequest, _ outcome: SystemExtensionOutcome = .completed) {
        delegate?.systemExtension(request, didFinishWith: outcome)
    }
    func offerReplacement(_ request: SystemExtensionRequest, existing: String, replacement: String) -> ReplacementDecision? {
        delegate?.systemExtension(request, replacing: existing, with: replacement)
    }

    private static func role(of identifier: String) -> String {
        switch identifier {
        case ServiceNames.filterBundleIdentifier: "filter"
        case ServiceNames.endpointSecurityBundleIdentifier: "endpointSecurity"
        default: identifier
        }
    }
}

/// A saved configuration kept in memory. It starts empty; a test sets what the system would already hold and which calls fail.
@MainActor class FakeConfigurationStore: ProviderConfigurationStore {
    let name: String
    let log: DeploymentCallLog
    var isConfigured = false
    var isEnabled = false
    var loadFailure: FakeFailure?
    var saveFailure: FakeFailure?
    var removeFailure: FakeFailure?
    /// Whether a configuration is still saved after a `remove` that failed (a configuration that was never saved fails to remove, and is gone).
    var survivesFailedRemove = true

    init(name: String, log: DeploymentCallLog) {
        self.name = name
        self.log = log
    }

    func load() async throws {
        log.record("\(name).load")
        if let loadFailure { throw loadFailure }
    }

    func remove() async throws {
        log.record("\(name).remove")
        if let removeFailure {
            if !survivesFailedRemove { isConfigured = false }
            throw removeFailure
        }
        isConfigured = false
        isEnabled = false
    }

    /// The part of a save that does not depend on what is saved.
    func recordSave(_ what: String) throws {
        log.record("\(name).\(what)")
        if let saveFailure { throw saveFailure }
    }
}

@MainActor final class FakeFilterConfigurationStore: FakeConfigurationStore, FilterConfigurationStore {
    private(set) var saved: [FilterConfiguration] = []

    func saveEnabled(_ configuration: FilterConfiguration) async throws {
        try recordSave("save")
        saved.append(configuration)
        isConfigured = true
        isEnabled = true
    }

    func saveDisabled() async throws {
        try recordSave("saveDisabled")
        isEnabled = false
    }
}

@MainActor final class FakeDNSProxyConfigurationStore: FakeConfigurationStore, DNSProxyConfigurationStore {
    private(set) var saved: [DNSProxyConfiguration] = []
    private(set) var disabledSaves = 0

    func saveEnabled(_ configuration: DNSProxyConfiguration) async throws {
        try recordSave("save")
        saved.append(configuration)
        isConfigured = true
        isEnabled = true
    }

    func saveDisabled() async throws {
        try recordSave("saveDisabled")
        disabledSaves += 1
        isEnabled = false
    }
}

/// A daemon registration whose status is whatever the test sets.
@MainActor final class FakeDaemonRegistration: DaemonRegistration {
    private let log: DeploymentCallLog
    /// What the system reports about the registration (`nil`: not registered).
    var reportedStep: DeploymentStep?
    var isOutdated = false
    func rememberRegisteredJob() { isOutdated = false }
    var isBeingRenewed = false
    /// What the system reports after `register()`, when that changes it.
    var registering: DeploymentStep?
    var registerFailure: FakeFailure?
    /// How many registrations fail before one works.
    var registerFailures = Int.max
    var unregisterFailure: FakeFailure?

    init(log: DeploymentCallLog) { self.log = log }

    var step: DeploymentStep? {
        log.record("daemon.step")
        return reportedStep
    }

    func register() throws {
        log.record("daemon.register")
        if let registering { reportedStep = registering }
        if let registerFailure, registerFailures > 0 {
            registerFailures -= 1
            throw registerFailure
        }
    }

    func unregister() async throws {
        log.record("daemon.unregister")
        if let unregisterFailure { throw unregisterFailure }
    }
}

/// The app's login item, registered or not. `registers` is what the system reports once `register()` worked.
@MainActor final class FakeLoginItem: LoginItemRegistration {
    var step: DeploymentStep?
    var registers: DeploymentStep? = .completed
    var failure: FakeFailure?
    private(set) var calls: [String] = []

    func register() throws {
        calls.append("register")
        step = registers
        if let failure { throw failure }
    }
    func unregister() async throws {
        calls.append("unregister")
        if let failure { throw failure }
        step = nil
    }
}

@MainActor final class FakeSigningMetadata: SigningMetadata {
    var team: String? = "ABCDE12345"
}
