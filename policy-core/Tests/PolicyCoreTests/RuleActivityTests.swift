import Foundation
import Testing
@testable import PolicyCore

/// `RuleActivity` (SRP-MDL-05, SRP-CFG-06): one answer, with its reasons, to "is this rule in effect", shared with the matcher.
struct RuleActivityTests {
    private static let now = Date(timeIntervalSince1970: 5_000)

    private func reasons(
        _ rule: Rule, groups: [RuleGroup] = [], filter: Bool = true, profile: String? = nil, at now: Date = RuleActivityTests.now
    ) -> [RuleActivity.InactiveReason] {
        RuleActivity.inactiveReasons(of: rule, groups: groups, filterEnabled: filter, activeProfileID: profile, at: now)
    }

    @Test("a plain rule is active")
    func aPlainRuleIsActive() {
        let rule = Rule(id: "r", action: .allow)
        #expect(reasons(rule) == [])
        #expect(RuleActivity.isActive(rule, groups: [], activeProfileID: nil, at: Self.now))
    }

    @Test("each way to be inactive has its own reason")
    func eachWayToBeInactiveHasItsOwnReason() {
        var disabled = Rule(id: "d", action: .allow)
        disabled.enabled = false
        #expect(reasons(disabled) == [.ruleDisabled])
        #expect(reasons(Rule(id: "r", action: .allow), filter: false) == [.filterOff])
        var grouped = Rule(id: "g", action: .allow)
        grouped.groupID = "list"
        #expect(reasons(grouped, groups: [RuleGroup(id: "list", enabled: false)]) == [.groupDisabled])
        var offInWork = RuleGroup(id: "list")
        offInWork.disabledInProfiles = ["work"]
        #expect(reasons(grouped, groups: [offInWork], profile: "work") == [.groupOffInActiveProfile])
        #expect(reasons(grouped, groups: [offInWork], profile: "home") == [])
        #expect(reasons(grouped, groups: [offInWork]) == [], "no profile in force, nothing is switched off")
        #expect(reasons(grouped, groups: []) == [], "a group that is not listed does not switch the rule off")
        var scoped = Rule(id: "p", action: .allow)
        scoped.profileID = "work"
        #expect(reasons(scoped, profile: "home") == [.profileNotActive])
        #expect(reasons(scoped, profile: nil) == [.profileNotActive])
        #expect(reasons(scoped, profile: "work") == [])
    }

    @Test("reasons are listed in the order they are checked")
    func reasonsAreListedInTheOrderTheyAreChecked() {
        var rule = Rule(id: "r", action: .allow)
        rule.enabled = false
        rule.groupID = "list"
        rule.profileID = "work"
        rule.lifetime = Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(-1))
        #expect(
            reasons(rule, groups: [RuleGroup(id: "list", enabled: false)], filter: false, profile: "home") == [
                .filterOff, .ruleDisabled, .groupDisabled, .profileNotActive, .expired
            ])
    }

    /// Row 19: a date rule is live while the deadline is not earlier than now, so a deadline equal to now is still live.
    @Test("a date rule is live until its deadline is earlier than now")
    func aDateRuleIsLiveUntilItsDeadlineIsEarlierThanNow() {
        var rule = Rule(id: "r", action: .allow)
        rule.lifetime = Lifetime(.untilDate, deadline: Self.now)
        #expect(reasons(rule) == [])
        #expect(reasons(rule, at: Self.now.addingTimeInterval(0.001)) == [.expired])
    }

    @Test(
        "a lifetime bound to a process, login or boot is not judged without its fact",
        arguments: [LifetimeKind.untilProcessExit, .untilLogout, .untilRestart, .untilLogin, .once, .forever])
    func lifetimeBoundToAProcessLoginOrBootIsNotJudgedWithoutItsFact(kind: LifetimeKind) {
        var rule = Rule(id: "r", action: .allow)
        rule.lifetime = Lifetime(kind, token: "t")
        #expect(reasons(rule) == [])
    }

    /// The matcher asks the same predicates, so what is inactive here does not match a flow either.
    @Test("the engine agrees with the reasons", arguments: ["work", "home", nil] as [String?])
    func engineAgreesWithTheReasons(profile: String?) throws {
        var group = RuleGroup(id: "list")
        group.disabledInProfiles = ["work"]
        var rule = Rule(id: "r", action: .deny, destination: Destination(.domain, "example.com"))
        rule.groupID = "list"
        var other = rule
        other.id = "other"
        other.groupID = nil
        other.profileID = "home"
        let configuration = Configuration(
            policy: Policy(rules: [rule, other], groups: [group]),
            profiles: [Profile(id: "work", name: "Work"), Profile(id: "home", name: "Home")])
        var engine = try PolicyEngine(policy: configuration.policy(forProfile: profile))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/x"), userID: 1, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.1",
            verifiedHostnames: ["example.com"], profileID: profile, timestamp: Self.now)
        let decision = engine.evaluate(flow)
        for candidate in [rule, other] {
            let active = RuleActivity.isActive(candidate, groups: [group], activeProfileID: profile, at: Self.now)
            #expect(decision.matchingRuleIDs.contains(candidate.id) == active, "\(candidate.id)")
        }
    }
}
