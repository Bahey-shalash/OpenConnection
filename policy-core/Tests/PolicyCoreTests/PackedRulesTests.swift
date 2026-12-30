import Foundation
import Testing
@testable import PolicyCore

/// Long blocklists are asked in their packed form (`ListEntries`), every other rule through the tables of `RuleIndex`. Both have to give the
/// same answers. The other side of the comparison is the same policy with entries that do not say their priority: that means the same to
/// every rule of the ranking, but such an entry is not packed.
struct PackedRulesTests {
    private func unpacked(_ configuration: Configuration) -> Configuration {
        var configuration = configuration
        configuration.policy.rules = RuleList(
            configuration.policy.rules.map { rule in
                var rule = rule
                if rule.priority == 0 { rule.priority = nil }
                return rule
            })
        return configuration
    }

    @Test("a packed policy gives every answer the unpacked one gives", arguments: 0..<12)
    func aPackedPolicyGivesTheSameAnswers(seed: UInt64) throws {
        var random = RandomPolicy(seed: seed)
        let packed = try random.configuration().validated().configuration
        let whole = unpacked(packed)
        try #require(packed.policy.rules.packedRuns.count == 4)
        try #require(whole.policy.rules.packedRuns.isEmpty)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for profile in [nil, "home", "work"] {
            let engines = try [packed, whole].map { try PolicyEngine(policy: $0.policy(forProfile: profile).scoped(toProfile: profile)) }
            let matchers = engines.map(DNSBlockMatcher.init(engine:))
            #expect(matchers[0].blockingNameCount == matchers[1].blockingNameCount)
            for number in 0..<120 {
                var flow = random.flow("f\(number)")
                flow.profileID = profile
                let decisions = engines.map { $0.preview(flow) }
                #expect(try encoder.encode(decisions[0]) == encoder.encode(decisions[1]), "seed \(seed), \(flow)")
                if let id = decisions[0].ruleID, let rule = engines[0].explain(ruleID: id) {
                    #expect(engines[1].explain(ruleID: id) == rule)
                    let without = engines.map { $0.preview(flow, leavingOut: RuleOmission(of: rule)) }
                    #expect(try encoder.encode(without[0]) == encoder.encode(without[1]), "seed \(seed), without \(id), \(flow)")
                }
                let question = random.question()
                let answers = matchers.map {
                    $0.decision(
                        name: question.name, aliases: question.aliases, process: question.process, userID: question.userID, now: RandomPolicy.now,
                        bootID: nil, loginSessionID: nil)
                }
                #expect(answers[0] == answers[1], "seed \(seed), \(question)")
            }
        }
    }
}
