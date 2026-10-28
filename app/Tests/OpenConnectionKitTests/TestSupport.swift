import Foundation
import PolicyCore
@testable import OpenConnectionKit

final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ date: Date = Date(timeIntervalSince1970: 1_800_000_000)) { value = date }
    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func advance(_ seconds: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(seconds)
        lock.unlock()
    }
}

@MainActor func makeStore(_ clock: ManualClock = ManualClock(), persistence: any ConfigurationPersisting = InMemoryPersistence()) -> RuleStore {
    RuleStore(persistence: persistence, clock: { clock.now })
}
func domainRule(_ action: Action = .allow, _ domain: String = "example.com", process: String? = nil, id: String = UUID().uuidString) -> Rule {
    var r = Rule(id: id, action: action, destination: Destination(.domain, domain))
    if let process { r.process = IdentityPattern(path: process) }
    return r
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
    func respond(to request: AlertRequest, action: Action) async throws {
        if failResponses { throw StoreError.invalid("unreachable") }
        answers.append((request.id, action))
        requests.removeAll { $0.id == request.id }
    }
}
