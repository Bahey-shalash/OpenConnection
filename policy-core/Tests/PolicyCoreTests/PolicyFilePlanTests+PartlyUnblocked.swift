import Foundation
import Testing
@testable import PolicyCore

/// A name that another list still holds can get through all the same: that list is off in a profile, or has an exception.
struct PartlyUnblockedTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func list(_ id: String, off: [String]? = nil, _ exceptions: [ListException]? = nil) -> RuleGroup {
        var group = RuleGroup(id: id, isBlocklist: true)
        group.disabledInProfiles = off
        group.exceptions = exceptions
        return group
    }
    private func configuration(_ lists: [(RuleGroup, [String])], profiles: [String] = ["home"]) -> Configuration {
        Configuration(
            policy: Policy(rules: lists.flatMap { BlocklistParser.rules(for: $0.1, groupID: $0.0.id) }, groups: lists.map(\.0), mode: .silentAllow),
            profiles: profiles.map { Profile(id: $0, name: $0) })
    }
    private func plan(_ names: [String], _ current: Configuration) throws -> PolicyFilePlan {
        let file = PolicyFile(mode: .enforce, profiles: [:], lists: [.init(id: "ads", path: "ads.txt", format: .domains)], exceptions: [])
        return try PolicyFilePlan(file, lists: [try PolicyFileList(file.lists[0], data: PolicyFileList.text(names))], current: current)
    }

    @Test(
        "a name that gets through in a profile or by an exception counts",
        arguments: [
            (list("b"), [String]()),
            (list("b", off: ["home"]), ["x.example"]),
            (list("b", [ListException(id: "e", name: "x.example")]), ["x.example"]),
            (list("b", [ListException(id: "e", name: "a.x.example", profiles: ["home"])]), ["x.example"]),
            (list("b", [ListException(id: "e", name: "example", includesSubdomains: true)]), ["x.example"]),
            (list("b", [ListException(id: "e", name: "example")]), []),
            (list("b", [ListException(id: "e", name: "ax.example")]), []),
            (list("b", [ListException(id: "e", name: "x.example", expiresAt: .distantFuture)]), ["x.example"])
        ])
    func aNameThatGetsThroughSomewhereCounts(other: RuleGroup, expected: [String]) throws {
        let current = configuration([(Self.list("policy-file:ads"), ["x.example", "keep.example"]), (other, ["x.example"])])
        let plan = try plan(["keep.example"], current)
        #expect(plan.newlyUnblocked.isEmpty)
        #expect(plan.partlyUnblocked == expected)
        #expect(plan.weakens == !expected.isEmpty)
    }

    @Test("a second list that holds the name everywhere makes it safe, and an exception both lists had changes nothing")
    func aListThatHoldsTheNameEverywhereIsEnough() throws {
        let off = Self.list("b", off: ["home"])
        let current = configuration([(Self.list("policy-file:ads"), ["x.example", "keep.example"]), (off, ["x.example"]), (Self.list("c"), ["example"])])
        #expect(try !plan(["keep.example"], current).weakens)
        let same = [ListException(id: "e", name: "x.example", includesSubdomains: true)]
        let excepted = configuration([(Self.list("a", same), ["x.example"]), (Self.list("b", same), ["x.example"])])
        let after = configuration([(Self.list("b", same), ["x.example"])])
        let coverage = [excepted, after].map { NameCoverage($0.policy, groups: $0.policy.groups ?? []) }
        #expect(!coverage[0].loses("x.example", in: coverage[1], profiles: ["home"]))
    }

    /// A restored backup has such entries.
    @Test("every name of an entry with several names counts", arguments: [DestinationKind.domain, .host])
    func everyNameOfAnEntryWithSeveralNamesCounts(kind: DestinationKind) throws {
        var destination = Destination(kind)
        destination.values = ["x.example", "y.example"]
        var entry = Rule(id: "several", action: .deny, destination: destination)
        entry.groupID = "b"
        var current = configuration([(Self.list("policy-file:ads"), ["x.example", "z.example", "keep.example"]), (Self.list("b"), [])])
        current.policy.rules.append(entry)
        #expect(try plan(["keep.example"], current).newlyUnblocked == ["z.example"])
        entry.id = "own"
        entry.groupID = "policy-file:ads"
        entry.destination = Destination(.domain)
        entry.destination?.values = ["v.example", "w.example"]
        current.policy.rules.append(entry)
        #expect(try plan(["keep.example"], current).newlyUnblocked == ["v.example", "w.example", "z.example"])
    }

    @Test("a host entry that is switched off in its list holds nothing")
    func aSwitchedOffHostEntryHoldsNothing() throws {
        var host = Rule(id: "h", action: .deny, destination: Destination(.host, "x.example"))
        host.groupID = "b"
        var other = Self.list("b")
        var current = configuration([(Self.list("policy-file:ads"), ["x.example", "keep.example"]), (other, [])])
        current.policy.rules.append(host)
        #expect(try plan(["keep.example"], current).newlyUnblocked.isEmpty)
        other.disabledHosts = ["x.example"]
        current.policy.groups = [Self.list("policy-file:ads"), other]
        #expect(try plan(["keep.example"], current).newlyUnblocked == ["x.example"])
    }

    @Test("the approval code stands for the names that get through in part too")
    func theCodeCoversThem() throws {
        func code(_ other: RuleGroup) throws -> String {
            try plan(["keep.example"], configuration([(Self.list("policy-file:ads"), ["x.example", "keep.example"]), (other, ["x.example"])])).approvalCode()
        }
        #expect(try code(Self.list("b")) != code(Self.list("b", off: ["home"])))
    }

    /// The plan compares names; the DNS proxy asks `DNSBlockMatcher`. Whatever the matcher stops blocking, the plan must have announced.
    @Test("no change lets a name through unannounced", arguments: 0..<12)
    func nothingGetsThroughUnannounced(seed: UInt64) throws {
        var random = SplitMix(state: seed)
        let universe = ["x.example", "a.x.example", "b.a.x.example", "y.example", "a.y.example"]
        let asked = universe + ["q.x.example", "q.a.x.example", "q.y.example", "q.example"]
        func names() -> [String] { universe.filter { _ in Bool.random(using: &random) } }
        func group(_ id: String) -> RuleGroup {
            let exceptions = (0..<Int.random(in: 0...2, using: &random)).map { index in
                ListException(
                    id: "\(index)", name: universe.randomElement(using: &random)!, includesSubdomains: Bool.random(using: &random),
                    profiles: Bool.random(using: &random) ? ["home"] : nil, expiresAt: Bool.random(using: &random) ? now.addingTimeInterval(60) : nil)
            }
            return Self.list(id, off: Int.random(in: 0..<3, using: &random) == 0 ? ["home"] : nil, exceptions.isEmpty ? nil : exceptions)
        }
        var announced = 0
        for _ in 0..<150 {
            let current = configuration([(group("policy-file:ads"), names() + ["keep.example"]), (group("b"), names()), (group("c"), names())])
            let plan = try plan(names() + ["keep.example"], current)
            if !plan.partlyUnblocked.isEmpty { announced += 1 }
            let next = plan.applied(to: current)
            for profile in [nil, "home"] {
                let before = DNSBlockMatcher(engine: try PolicyEngine(policy: current.policy(forProfile: profile)))
                let after = DNSBlockMatcher(engine: try PolicyEngine(policy: next.policy(forProfile: profile)))
                for time in [now, now.addingTimeInterval(120)] {
                    let open = asked.filter {
                        before.decision(name: $0, process: nil, now: time) != nil && after.decision(name: $0, process: nil, now: time) == nil
                    }
                    #expect(open.isEmpty || plan.weakens, "\(open) in \(profile ?? "no profile")")
                    for name in open {
                        let said = plan.newlyUnblocked + plan.partlyUnblocked
                        #expect(said.contains { name == $0 || name.hasSuffix("." + $0) }, "\(name) is not among \(said)")
                    }
                }
            }
        }
        #expect(announced > 0)
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }
}
