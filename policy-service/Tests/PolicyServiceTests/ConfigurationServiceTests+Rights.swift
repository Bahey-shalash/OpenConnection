import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// What one person may do to another's part of the configuration: the way a change is written makes no difference to who may make it.
/// Pins invariants.md F31.
extension ConfigurationServiceTests {
    private func rule(_ id: String, owner: UInt32? = nil, group: String? = nil, action: Action = .deny) -> Rule {
        var rule = Rule(id: id, action: action, destination: Destination(.ip, "192.0.2.\(id.count)"))
        rule.userID = owner
        rule.groupID = group
        return rule
    }
    /// The fixture's person is 501, an ordinary user where they are not made an administrator.
    private var shared: Configuration {
        Configuration(
            policy: Policy(
                rules: [rule("everyone"), rule("mine", owner: 501), rule("theirs", owner: 502), rule("grouped", owner: 502, group: "g")],
                groups: [RuleGroup(id: "g"), RuleGroup(id: "free")]),
            profiles: [Profile(id: "work", name: "Work")])
    }
    private func replacing(_ change: (inout Configuration) -> Void) -> ConfigurationOperation {
        var next = shared
        change(&next)
        return .replaceConfiguration(next)
    }
    private func tries(_ operation: ConfigurationOperation, as actor: ConfigurationActor) async throws -> ServiceError? {
        let f = try await fixture(shared)
        try await turnOn(f, #""allowGlobalRuleEditing":true"#)
        return await error { _ = try await f.service.apply(ConfigurationChange(expectedRevision: 1, operations: [operation]), as: actor) }
    }

    @Test("a person who may edit the rules for everyone cannot change the mode, a profile or another person's rules by replacing it all")
    func replacingEverythingReachesNoFurther() async throws {
        let refused: [(String, ConfigurationOperation)] = [
            ("mode", replacing { $0.policy.mode = .silentAllow }), ("profile gone", replacing { $0.profiles = [] }),
            ("profile's mode", replacing { $0.profiles[0].mode = .silentAllow }), ("rule gone", replacing { $0.policy.rules.removeRules(withIDs: ["theirs"]) }),
            ("rule changed", replacing { $0.policy.rules[2].action = .allow }), ("rule taken over", replacing { $0.policy.rules[2].userID = 501 }),
            ("rule made for them", replacing { $0.policy.rules.append(rule("planted", owner: 502, action: .allow)) }),
            ("group with their rule", .deleteGroup(id: "g", deleteRules: true))
        ]
        for (what, operation) in refused {
            #expect(try await tries(operation, as: standard()) == .unauthorized, "\(what)")
            #expect(try await tries(operation, as: administrator()) == nil, "\(what)")
        }
    }

    @Test("such a person still replaces the rules for everyone and their own")
    func replacingWhatIsTheirsToChange() async throws {
        let allowed: [(String, ConfigurationOperation)] = [
            ("nothing", replacing { _ in }), ("rule for everyone", replacing { $0.policy.rules[0].action = .allow }),
            ("own rule", replacing { $0.policy.rules[1].action = .allow }), ("own rule gone", replacing { $0.policy.rules.removeRules(withIDs: ["mine"]) }),
            ("order", replacing { $0.policy.rules = RuleList($0.policy.rules.individual.reversed()) }),
            ("the mode, said outright", replacing { $0.policy.mode = .interactive }), ("group", .deleteGroup(id: "free", deleteRules: true))
        ]
        for (what, operation) in allowed { #expect(try await tries(operation, as: standard()) == nil, "\(what)") }
    }
}
