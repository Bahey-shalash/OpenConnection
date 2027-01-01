import Clocks
import Foundation
import PolicyCore
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// Suspends until `condition` holds, yielding between checks instead of sleeping. It is for an effect the code under test is already
/// producing (a task it started, an observation callback). The real-time `limit` ends only a wait that a regression made endless, and
/// records an issue at the line of the call.
@MainActor func until(
    _ what: String, limit: TimeInterval = 60, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @MainActor () -> Bool
) async {
    let deadline = DispatchTime.now() + limit
    while !condition() {
        guard DispatchTime.now() < deadline else {
            Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
            return
        }
        // A sleep, not a yield: a yielding loop keeps the main actor busy at high priority, and in a full parallel run the background
        // work the condition waits for did not get a thread within the limit.
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// Expects an identifier the app made to be a UUID in upper case, as `UUID().uuidString` writes it.
func expectUpperCaseUUID(_ id: String, _ what: String, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(UUID(uuidString: id) != nil, "\(what) is a UUID: \(id)", sourceLocation: sourceLocation)
    #expect(id == id.uppercased(), "\(what) is upper case", sourceLocation: sourceLocation)
}

@MainActor func makeStore(_ clock: any WallClock = ManualClock(), persistence: any ConfigurationPersisting = InMemoryPersistence()) -> RuleStore {
    RuleStore(persistence: persistence, clock: clock)
}
func domainRule(_ action: Action = .allow, _ domain: String = "example.com", process: String? = nil, id: String = UUID().uuidString) -> Rule {
    var r = Rule(id: id, action: action, destination: Destination(.domain, domain))
    if let process { r.process = IdentityPattern(path: process) }
    return r
}
/// A rule a program suggested and nobody has decided about.
func suggestedRule() -> Rule {
    var rule = domainRule(.allow, "api.example.com", process: "/usr/bin/curl", id: Rule.proposalIDPrefix + "1")
    rule.enabled = false
    return rule
}
func sampleRequest(
    host: String? = "files.example.org", port: UInt16? = 443, instance: String? = "inst-1", session: String? = "sess-1", boot: String? = "boot-1",
    local: Bool = false
) -> AlertRequest {
    AlertRequest(
        flowID: UUID().uuidString, processPath: "/usr/bin/curl", processCodeID: "com.example.curl", processTeam: "ABCDE12345", remoteAddress: "203.0.113.7",
        remotePort: port, verifiedHostnames: host.map { [$0] } ?? [], isLocalNetwork: local, processInstanceID: instance, loginSessionID: session, bootID: boot)
}
actor FakeSource: PromptSource {
    var requests: [AlertRequest]
    var failResponses = false
    private(set) var answers: [(UUID, Action)] = []
    init(_ requests: [AlertRequest] = []) { self.requests = requests }
    func setFail(_ v: Bool) { failResponses = v }
    func fetchRequests() async throws -> [AlertRequest] { requests }
    /// What the person does while an answer is on its way.
    private var whileAnswering: (@MainActor @Sendable () -> Void)?
    func doWhileAnswering(_ act: @escaping @MainActor @Sendable () -> Void) { whileAnswering = act }
    func respond(to request: AlertRequest, action: Action) async throws {
        await whileAnswering?()
        if failResponses { throw StoreError.invalid("unreachable") }
        answers.append((request.id, action))
        requests.removeAll { $0.id == request.id }
    }
}
