import Foundation
import XCTest
@testable import PolicyCore

/// `RulePriority`: the named priorities and the one the engine needs for an allow to beat a blocklist hit (row 7).
final class RulePriorityTests: XCTestCase {
    private func decide(allowPriority: Int, allow destination: Destination) throws -> Decision {
        var entry = Rule(id: "entry", action: .deny, destination: Destination(.domain, "tracker.example"))
        entry.groupID = "list"
        let allow = Rule(id: "allow", action: .allow, priority: allowPriority, destination: destination)
        var engine = try PolicyEngine(policy: Policy(rules: [entry, allow], groups: [RuleGroup(id: "list", isBlocklist: true)]))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/x"), userID: 1, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.1",
            verifiedHostnames: ["tracker.example"], timestamp: .distantPast)
        return engine.evaluate(flow)
    }

    func testTheNamedPrioritiesAreTheStoredValues() {
        XCTAssertEqual([RulePriority.regular, RulePriority.high, RulePriority.extraHigh], [0, 1, 2])
        XCTAssertEqual(RulePriority.overridesBlocklist, RulePriority.high)
    }

    func testAnAllowAtTheOverridePriorityBeatsABlocklistHitAndOneBelowDoesNot() throws {
        for destination in [Destination(.host, "tracker.example"), Destination(.domain, "tracker.example")] {
            XCTAssertEqual(try decide(allowPriority: RulePriority.overridesBlocklist, allow: destination).action, .allow, "\(destination.kind)")
            XCTAssertEqual(try decide(allowPriority: RulePriority.regular, allow: destination).action, .deny, "\(destination.kind)")
        }
    }
}
