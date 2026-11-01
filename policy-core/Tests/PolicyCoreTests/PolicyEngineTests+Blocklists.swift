import Foundation
import Testing
@testable import PolicyCore

/// Spec row 9: disabled blocklist entries.
extension PolicyEngineTests {
    @Test("a disabled domain skips only that suffix")
    func aDisabledDomainSkipsOnlyThatSuffix() throws {
        let entries: [(String, DestinationKind, String)] = [("parent", .domain, "example.com"), ("child", .domain, "a.example.com")]
        var (rules, groups) = blocklistGroup(entries, group: RuleGroup(id: "bl", isBlocklist: true, disabledDomains: ["A.example.com"]))
        var e = try makeEngine(rules, groups: groups)
        var result = e.evaluate(rowFlow(names: ["x.a.example.com"]))
        #expect(result.action == .deny, "the shorter enabled suffix still blocks")
        #expect(result.ruleID == "parent")
        #expect(result.blocklistHit == BlocklistHit(kind: .domain, groupID: "bl", entry: "example.com"))
        (rules, groups) = blocklistGroup(entries, group: RuleGroup(id: "bl", isBlocklist: true, disabledDomains: ["a.example.com", "example.com"]))
        e = try makeEngine(rules, groups: groups)
        #expect(e.evaluate(rowFlow(names: ["x.a.example.com"])).action == .ask)
        (rules, groups) = blocklistGroup(entries, group: RuleGroup(id: "bl", isBlocklist: true, disabledDomains: ["example.com"]))
        e = try makeEngine(rules, groups: groups)
        result = e.evaluate(rowFlow(names: ["x.a.example.com"]))
        #expect(result.ruleID == "child")
        #expect(e.evaluate(rowFlow(names: ["b.example.com"])).action == .ask)
    }
    @Test("the longest enabled suffix is the attribution")
    func theLongestEnabledSuffixIsTheAttribution() throws {
        let (rules, groups) = blocklistGroup(
            [("parent", .domain, "example.com"), ("child", .domain, "a.example.com")], group: RuleGroup(id: "bl", isBlocklist: true))
        var e = try makeEngine(rules, groups: groups)
        let result = e.evaluate(rowFlow(names: ["x.a.example.com"]))
        #expect(result.ruleID == "child")
        #expect(result.selectionStatus == .mappedComparator)
    }
    @Test("disabled hosts and IP ranges are skipped")
    func disabledHostsAndIPRangesAreSkipped() throws {
        var (rules, groups) = blocklistGroup(
            [("host", .host, "tracker.example"), ("ip", .ip, "203.0.113.5")],
            group: RuleGroup(id: "bl", isBlocklist: true, disabledHosts: ["Tracker.example"], disabledIPRanges: ["203.0.113.5"]))
        var e = try makeEngine(rules, groups: groups)
        #expect(e.evaluate(rowFlow("198.51.100.1", names: ["tracker.example"])).action == .ask)
        #expect(e.evaluate(rowFlow()).action == .ask)
        (rules, groups) = blocklistGroup([("host", .host, "tracker.example"), ("ip", .ip, "203.0.113.5")], group: RuleGroup(id: "bl", isBlocklist: true))
        e = try makeEngine(rules, groups: groups)
        #expect(e.evaluate(rowFlow("198.51.100.1", names: ["tracker.example"])).blocklistHit?.kind == .host)
        #expect(e.evaluate(rowFlow()).blocklistHit?.kind == .ip)
        #expect(throws: (any Error).self) { try makeEngine([], groups: [RuleGroup(id: "plain", disabledDomains: ["x.example"])]) }
    }

    /// BUG-CORE-09: disabled address ranges are compared as parsed intervals, and a list-valued rule keeps its enabled values.
    @Test("disabled IP ranges match by interval and per value")
    func disabledIPRangesMatchByIntervalAndPerValue() throws {
        func action(_ values: [String], disabled: [String], address: String) throws -> Action {
            var destination = Destination(.ip)
            destination.values = values
            let (rules, groups) = blocklistGroup([("ip", .ip, "")], group: RuleGroup(id: "bl", isBlocklist: true, disabledIPRanges: disabled))
            var rule = rules[0]
            rule.destination = destination
            var e = try makeEngine([rule], groups: groups)
            return e.evaluate(rowFlow(address)).action
        }
        // One of two values switched off: only the other still blocks.
        #expect(try action(["203.0.113.5", "198.51.100.7"], disabled: ["203.0.113.5"], address: "203.0.113.5") == .ask)
        #expect(try action(["203.0.113.5", "198.51.100.7"], disabled: ["203.0.113.5"], address: "198.51.100.7") == .deny)
        // The disabled range is written as a CIDR, the rule value as a dash range: same addresses.
        #expect(try action(["203.0.113.0-203.0.113.255"], disabled: ["203.0.113.0/24"], address: "203.0.113.9") == .ask)
        // A disabled block that covers a smaller rule value switches it off; a disabled part of a larger value does not.
        #expect(try action(["203.0.113.64-203.0.113.127"], disabled: ["203.0.113.0/24"], address: "203.0.113.70") == .ask)
        #expect(try action(["203.0.113.0-203.0.113.255"], disabled: ["203.0.113.0/26"], address: "203.0.113.200") == .deny)
        // Nothing disabled that matches: the rule blocks as before.
        #expect(try action(["203.0.113.5"], disabled: ["192.0.2.0/24"], address: "203.0.113.5") == .deny)
    }

    // MARK: Row 19
}
