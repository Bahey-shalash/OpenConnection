import Foundation
import Testing

@testable import PolicyCore

extension PackedRulesTests {
    @Test("the entries found for a connection's names and address give the engine the answer the whole lists give", arguments: 0..<12)
    func theEntriesFoundGiveTheAnswerOfTheWholeLists(seed: UInt64) throws {
        var random = RandomPolicy(seed: seed)
        let configuration = try random.configuration().validated().configuration
        try #require(configuration.policy.rules.packedRuns.count == 4)
        for profile in [nil, "home", "work"] {
            let policy = try configuration.policy(forProfile: profile).scoped(toProfile: profile)
            let whole = try PolicyEngine(policy: policy)
            var found = 0
            for number in 0..<120 {
                var flow = random.flow("f\(number)")
                flow.profileID = profile
                let names = [flow.connectName, flow.assertedHostname].compactMap { $0 } + (flow.verifiedHostnames ?? []) + (flow.suspectedHostnames ?? [])
                var entries = policy.rules.packedEntries(naming: nil, at: flow.remoteAddress)
                for name in names { entries += policy.rules.packedEntries(naming: name, at: nil) }
                var seen = Set<String>()
                var part = policy
                part.rules = RuleList(policy.rules.individual + entries.filter { seen.insert($0.id).inserted })
                found += seen.count
                let decisions = [whole.preview(flow), try PolicyEngine(policy: part).preview(flow)]
                #expect(decisions[0].action == decisions[1].action, "seed \(seed), \(flow)")
                #expect(decisions[0].matchingRuleIDs == decisions[1].matchingRuleIDs, "seed \(seed), \(flow)")
            }
            #expect(found > 0)
        }
    }
}
