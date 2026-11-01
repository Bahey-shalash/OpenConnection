import Clocks
import Foundation
import PolicyCore
import PortsTestSupport
import Testing
import XCTest
@testable import OpenConnectionKit

/// Suspends until `condition` holds, yielding between checks instead of sleeping. It is for an effect the code under test is already
/// producing (a task it started, an observation callback). The real-time `limit` ends only a wait that a regression made endless.
///
/// It serves both frameworks while the package has both: a Swift Testing test gets an `Issue` at the line of the call, an XCTest case a failure
/// there. (The Swift Testing macro `#_sourceLocation` cannot be a default here: an XCTest file that does not import Testing could not call it.)
/// The XCTest branch goes with the last XCTest suite.
@MainActor func until(
    _ what: String, limit: TimeInterval = 10, fileID: String = #fileID, file: StaticString = #filePath, line: UInt = #line,
    _ condition: @MainActor () -> Bool
) async {
    let deadline = DispatchTime.now() + limit
    while !condition() {
        guard DispatchTime.now() < deadline else {
            if Test.current != nil {
                Issue.record(
                    "timed out waiting for \(what)", sourceLocation: SourceLocation(fileID: fileID, filePath: "\(file)", line: Int(line), column: 1))
            } else {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
            }
            return
        }
        await Task.yield()
    }
}

@MainActor func makeStore(_ clock: any WallClock = ManualClock(), persistence: any ConfigurationPersisting = InMemoryPersistence()) -> RuleStore {
    RuleStore(persistence: persistence, clock: clock)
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
