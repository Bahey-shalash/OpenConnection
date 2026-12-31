import DNSProxyCore
import Foundation
import PolicyWire
import PortsTestSupport
import Testing

@testable import DNSSettingsConversion

private let ourFilter = ServiceNames.filterBundleIdentifier
private let ourEndpointSecurity = ServiceNames.endpointSecurityBundleIdentifier
private let foreign = "com.example.other"

/// `DeploymentController` (Sources/DeploymentController.swift) on in-memory ports: the activation and uninstall path of the firewall, the order
/// of its calls, the replacement guard and what each failure reports (DIP-DEP-02). A step that waits on the system is driven by the fake
/// service's answers and by `ManualClock`. Topics sit in extensions: activation here, `+Configuration` (the filter and DNS proxy
/// configurations and DNS proxy updates), `+Daemon` (registration and the installed state), `+Uninstall` and `+UninstallProblems`.
@MainActor
struct DeploymentControllerTests {
    let log = DeploymentCallLog()
    let clock = ManualClock()
    let service: FakeSystemExtensionService
    let filter: FakeFilterConfigurationStore
    let dnsProxy: FakeDNSProxyConfigurationStore
    let daemon: FakeDaemonRegistration
    let loginItem = FakeLoginItem()
    let signing = FakeSigningMetadata()
    let controller: DeploymentController

    init() {
        service = FakeSystemExtensionService(log: log)
        filter = FakeFilterConfigurationStore(name: "filter", log: log)
        dnsProxy = FakeDNSProxyConfigurationStore(name: "dnsProxy", log: log)
        daemon = FakeDaemonRegistration(log: log)
        controller = DeploymentController(
            clock: clock, systemExtensions: service, filterConfiguration: filter, dnsProxyConfiguration: dnsProxy, daemon: daemon,
            loginItem: loginItem, signingMetadata: signing)
    }

    var filterID: String { ourFilter }
    var endpointSecurityID: String { ourEndpointSecurity }

    /// Proxy settings the host would supply; `.system` needs no resolver, so nothing else is involved.
    func proxySettings(activeProfile: String? = nil) -> DNSProxySettings {
        var settings = DNSProxySettings(source: .system)
        settings.activeProfile = activeProfile
        return settings
    }

    /// Lets the tasks the controller started run. They wait for nothing but the fakes, so a bounded number of yields is enough: a task that
    /// has not ended by then waits for something that is not coming, which the test then finds out. It never waits for time.
    func settle() async {
        for _ in 0..<200 { await Task.yield() }
    }

    /// Suspends until `condition` holds, yielding between checks, and records an issue after a bounded number of them.
    func until(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<1000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("gave up waiting for \(what)", sourceLocation: sourceLocation)
    }

    /// The filter's activation request, which `activateFilter()` must have submitted.
    func filterActivation(sourceLocation: SourceLocation = #_sourceLocation) throws -> SystemExtensionRequest {
        try #require(service.requests(.activation, filterID).last, "the filter activation was submitted", sourceLocation: sourceLocation)
    }

    /// Activates the filter, answers `outcome` and lets the configuration work that follows finish.
    func activateFilterAndAnswer(_ outcome: SystemExtensionOutcome = .completed) async throws {
        try controller.activateFilter()
        service.finish(try filterActivation(), outcome)
        await settle()
    }

    /// True when the log holds these entries in this relative order (other entries may lie between them).
    func logHasInOrder(_ entries: [String]) -> Bool {
        var from = 0
        for entry in entries {
            guard let found = log.entries[from...].firstIndex(of: entry) else { return false }
            from = found + 1
        }
        return true
    }

    func sameDictionary(_ first: [String: Any], _ second: [String: Any]) -> Bool { NSDictionary(dictionary: first).isEqual(to: second) }
}

extension DeploymentControllerTests {
    /// The user actions that need a signing team.
    enum Entry: Sendable, CustomTestStringConvertible {
        case activateFilter, activateEndpointSecurity, registerDaemon

        var testDescription: String {
            switch self {
            case .activateFilter: "activate the filter"
            case .activateEndpointSecurity: "activate Endpoint Security"
            case .registerDaemon: "register the daemon"
            }
        }
    }

    /// One row of the replacement guard: what is installed, what would replace it, which extension the request is for, and the answer.
    struct Replacement: Sendable, CustomTestStringConvertible {
        let title: String
        let existing: String
        let replacement: String
        let requested: String
        let expected: ReplacementDecision

        var testDescription: String { title }
    }

    private func perform(_ entry: Entry) throws {
        switch entry {
        case .activateFilter: try controller.activateFilter()
        case .activateEndpointSecurity: try controller.activateEndpointSecurity()
        case .registerDaemon: try controller.registerPolicyDaemon()
        }
    }

    @Test(
        "a build without a valid signing team refuses every user action and starts nothing",
        arguments: [nil, "", "ABCDE1234", "ABCDE123456", "abcde12345", "ABCDE-2345", "ABCDE1234É"] as [String?],
        [Entry.activateFilter, .activateEndpointSecurity, .registerDaemon])
    func buildWithoutValidSigningTeamRefusesEveryAction(team: String?, entry: Entry) {
        signing.team = team
        let error = #expect(throws: NSError.self) { try perform(entry) }
        #expect(error?.domain == "OpenConnection.Deployment")
        #expect(error?.code == 1)
        #expect(error?.localizedDescription == "This copy of OpenConnection is not signed, so macOS does not let it add its parts.")
        #expect(log.entries.isEmpty, "nothing reached the system: \(log.entries)")
        #expect(controller.extensionStep == .idle)
        #expect(controller.endpointSecurityStep == .idle)
        #expect(controller.daemonStep == .idle)
    }

    @Test("a team of ten capitals and digits is accepted", arguments: ["ABCDE12345", "0123456789", "ZZZZZZZZZZ", "AAAAAAAAAA"])
    func teamOfTenCapitalsAndDigitsIsAccepted(team: String) throws {
        signing.team = team
        try controller.activateFilter()
        #expect(log.entries == ["submit activation filter"])
    }

    @Test("activating the filter submits one activation request for the filter extension")
    func activatingTheFilterSubmitsOneActivationRequest() throws {
        try controller.activateFilter()
        let request = try #require(service.submitted.first)
        #expect(service.submitted.count == 1)
        #expect(request.kind == .activation)
        #expect(request.identifier == ServiceNames.filterBundleIdentifier)
        #expect(controller.extensionStep == .requested)
        #expect(controller.status == "System extension activation requested.")
        #expect(log.entries == ["submit activation filter"], "nothing else is called before the system answers")
    }

    @Test("a second activation while the first is pending submits nothing")
    func secondActivationWhilePendingSubmitsNothing() throws {
        try controller.activateFilter()
        try controller.activateFilter()
        #expect(service.submitted.count == 1)
    }

    @Test("an activation that has ended can be requested again", arguments: [SystemExtensionOutcome.completed, .needsRestart])
    func endedActivationCanBeRequestedAgain(outcome: SystemExtensionOutcome) async throws {
        try await activateFilterAndAnswer(outcome)
        try controller.activateFilter()
        #expect(service.requests(.activation, filterID).count == 2)
    }

    @Test("the filter and Endpoint Security activations are separate requests that do not block each other")
    func filterAndEndpointSecurityActivationsAreIndependent() throws {
        try controller.activateFilter()
        try controller.activateEndpointSecurity()
        try controller.activateEndpointSecurity()
        #expect(service.requests(.activation, filterID).count == 1)
        #expect(service.requests(.activation, endpointSecurityID).count == 1)
        #expect(controller.endpointSecurityStep == .requested)
        #expect(controller.endpointSecurityStatus == "Endpoint Security extension activation requested.")
    }

    @Test("when the activation completes nothing is configured before it, the filter first and then the DNS proxy")
    func activationCompletesBeforeAnythingIsConfigured() async throws {
        controller.dnsProxySettings = proxySettings()
        try controller.activateFilter()
        await settle()
        #expect(log.entries == ["submit activation filter"], "nothing is configured while the extension is not active")
        service.finish(try filterActivation())
        #expect(controller.extensionStep == .completed)
        await settle()
        #expect(logHasInOrder(["submit activation filter", "filter.load", "filter.save"]), "\(log.entries)")
        #expect(logHasInOrder(["submit activation filter", "dnsProxy.load", "dnsProxy.save"]), "\(log.entries)")
        #expect(logHasInOrder(["filter.load", "dnsProxy.load"]), "the filter is requested first: \(log.entries)")
        #expect(controller.filterConfigurationStep == .completed)
        #expect(controller.dnsProxyConfigurationStep == .completed)
        #expect(controller.status == "Filter configuration saved. Runtime verification is still required.")
        #expect(controller.dnsProxyStatus == "DNS proxy configuration saved. Runtime verification is still required.")
    }

    @Test("an activation that completes after a restart waits for approval and configures nothing")
    func activationNeedingARestartConfiguresNothing() async throws {
        controller.dnsProxySettings = proxySettings()
        try await activateFilterAndAnswer(.needsRestart)
        #expect(controller.extensionStep == .awaitingApproval)
        #expect(controller.status == "macOS reports activation needs a restart before completion.")
        #expect(log.entries == ["submit activation filter"])
        #expect(controller.filterConfigurationStep == .idle)
    }

    @Test("a failed activation reports the system's message")
    func failedActivationReportsTheMessage() async throws {
        try controller.activateFilter()
        service.fail(try filterActivation(), "user declined")
        await settle()
        #expect(controller.extensionStep == .failed("user declined"))
        #expect(controller.status == "Activation failed: user declined")
        #expect(log.entries == ["submit activation filter"])
        try controller.activateFilter()
        #expect(service.requests(.activation, filterID).count == 2, "the failed request is no longer pending")
    }

    @Test("an extension that waits for the user's approval is shown as waiting")
    func extensionWaitingForApprovalIsShownAsWaiting() throws {
        try controller.activateFilter()
        service.needsUserApproval(try filterActivation())
        #expect(controller.extensionStep == .awaitingApproval)
        #expect(controller.status == "Approve the extension in macOS System Settings to continue.")
        #expect(controller.endpointSecurityStep == .idle)
    }

    @Test("Endpoint Security waits for approval and Full Disk Access on its own")
    func endpointSecurityWaitingForApprovalIsShownOnItsOwn() throws {
        try controller.activateEndpointSecurity()
        service.needsUserApproval(try #require(service.requests(.activation, endpointSecurityID).last))
        #expect(controller.endpointSecurityStep == .awaitingApproval)
        #expect(controller.endpointSecurityStatus == "Approve the Endpoint Security extension in System Settings (it also needs Full Disk Access).")
        #expect(controller.extensionStep == .idle)
        #expect(controller.status == "Deployment has not been requested.")
    }

    @Test(
        "an Endpoint Security answer is shown on its own steps and configures nothing",
        arguments: [
            (EndpointSecurityAnswer.completed, DeploymentStep.completed, "Endpoint Security extension activated. Runtime verification is still required."),
            (.needsRestart, .awaitingApproval, "macOS reports the Endpoint Security extension needs a restart before completion."),
            (.failed, .failed("denied"), "Endpoint Security activation failed: denied")
        ])
    func endpointSecurityAnswerIsShownOnItsOwnSteps(answer: EndpointSecurityAnswer, step: DeploymentStep, text: String) async throws {
        try controller.activateEndpointSecurity()
        let request = try #require(service.requests(.activation, endpointSecurityID).last)
        switch answer {
        case .completed: service.finish(request)
        case .needsRestart: service.finish(request, .needsRestart)
        case .failed: service.fail(request, "denied")
        }
        await settle()
        #expect(controller.endpointSecurityStep == step)
        #expect(controller.endpointSecurityStatus == text)
        #expect(controller.extensionStep == .idle)
        #expect(controller.status == "Deployment has not been requested.")
        #expect(log.entries == ["submit activation endpointSecurity"], "no configuration is touched: \(log.entries)")
        try controller.activateEndpointSecurity()
        #expect(service.requests(.activation, endpointSecurityID).count == 2, "the answered request is no longer pending")
    }

    @Test(
        "an extension is replaced only by a new version of one of ours, for the request that asked",
        arguments: [
            Replacement(title: "the filter by the filter", existing: ourFilter, replacement: ourFilter, requested: ourFilter, expected: .replace),
            Replacement(
                title: "Endpoint Security by Endpoint Security", existing: ourEndpointSecurity, replacement: ourEndpointSecurity,
                requested: ourEndpointSecurity, expected: .replace),
            Replacement(
                title: "the filter by Endpoint Security", existing: ourFilter, replacement: ourEndpointSecurity, requested: ourEndpointSecurity,
                expected: .cancel),
            Replacement(
                title: "Endpoint Security by the filter", existing: ourEndpointSecurity, replacement: ourFilter, requested: ourFilter, expected: .cancel),
            Replacement(title: "a foreign extension by itself", existing: foreign, replacement: foreign, requested: foreign, expected: .cancel),
            Replacement(title: "the filter by a foreign extension", existing: ourFilter, replacement: foreign, requested: foreign, expected: .cancel),
            Replacement(title: "a foreign extension by the filter", existing: foreign, replacement: ourFilter, requested: ourFilter, expected: .cancel),
            Replacement(
                title: "the filter for a request about Endpoint Security", existing: ourFilter, replacement: ourFilter, requested: ourEndpointSecurity,
                expected: .cancel),
            Replacement(
                title: "Endpoint Security for a request about the filter", existing: ourEndpointSecurity, replacement: ourEndpointSecurity,
                requested: ourFilter, expected: .cancel)
        ])
    func extensionIsReplacedOnlyByANewVersionOfOneOfOurs(row: Replacement) {
        let request = SystemExtensionRequest(kind: .activation, identifier: row.requested)
        #expect(service.offerReplacement(request, existing: row.existing, replacement: row.replacement) == row.expected)
    }
}

/// How the system answers an Endpoint Security activation.
enum EndpointSecurityAnswer: Sendable, CustomTestStringConvertible {
    case completed, needsRestart, failed

    var testDescription: String {
        switch self {
        case .completed: "completes"
        case .needsRestart: "completes after a restart"
        case .failed: "fails"
        }
    }
}
