import Foundation
import Testing
@testable import PolicyCore

/// `RulePriority`: the named priorities and the one the engine needs for an allow to beat a blocklist hit (row 7).
struct RulePriorityTests {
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

    @Test("the named priorities are the stored values")
    func theNamedPrioritiesAreTheStoredValues() {
        let stored: [Int] = [RulePriority.regular, RulePriority.high, RulePriority.extraHigh]
        #expect(stored == [0, 1, 2])
        #expect(RulePriority.overridesBlocklist == RulePriority.high)
    }

    @Test(
        "an allow at the override priority beats a blocklist hit and one below does not",
        arguments: [Destination(.host, "tracker.example"), Destination(.domain, "tracker.example")])
    func allowAtTheOverridePriorityBeatsABlocklistHitAndOneBelowDoesNot(destination: Destination) throws {
        #expect(try decide(allowPriority: RulePriority.overridesBlocklist, allow: destination).action == .allow, "at the override priority")
        #expect(try decide(allowPriority: RulePriority.regular, allow: destination).action == .deny, "below it")
    }
}
