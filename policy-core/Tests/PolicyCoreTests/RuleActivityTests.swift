import Foundation
import XCTest
@testable import PolicyCore

/// `RuleActivity` (SRP-MDL-05, SRP-CFG-06): one answer, with its reasons, to "is this rule in effect", shared with the matcher.
final class RuleActivityTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 5_000)

    private func reasons(
        _ rule: Rule, groups: [RuleGroup] = [], filter: Bool = true, profile: String? = nil, at now: Date = RuleActivityTests.now
    ) -> [RuleActivity.InactiveReason] {
        RuleActivity.inactiveReasons(of: rule, groups: groups, filterEnabled: filter, activeProfileID: profile, at: now)
    }

    func testAPlainRuleIsActive() {
        let rule = Rule(id: "r", action: .allow)
        XCTAssertEqual(reasons(rule), [])
        XCTAssertTrue(RuleActivity.isActive(rule, groups: [], activeProfileID: nil, at: Self.now))
    }

    func testEachWayToBeInactiveHasItsOwnReason() {
        var disabled = Rule(id: "d", action: .allow)
        disabled.enabled = false
        XCTAssertEqual(reasons(disabled), [.ruleDisabled])
        XCTAssertEqual(reasons(Rule(id: "r", action: .allow), filter: false), [.filterOff])
        var grouped = Rule(id: "g", action: .allow)
        grouped.groupID = "list"
        XCTAssertEqual(reasons(grouped, groups: [RuleGroup(id: "list", enabled: false)]), [.groupDisabled])
        var offInWork = RuleGroup(id: "list")
        offInWork.disabledInProfiles = ["work"]
        XCTAssertEqual(reasons(grouped, groups: [offInWork], profile: "work"), [.groupOffInActiveProfile])
        XCTAssertEqual(reasons(grouped, groups: [offInWork], profile: "home"), [])
        XCTAssertEqual(reasons(grouped, groups: [offInWork]), [], "no profile in force, nothing is switched off")
        XCTAssertEqual(reasons(grouped, groups: []), [], "a group that is not listed does not switch the rule off")
        var scoped = Rule(id: "p", action: .allow)
        scoped.profileID = "work"
        XCTAssertEqual(reasons(scoped, profile: "home"), [.profileNotActive])
        XCTAssertEqual(reasons(scoped, profile: nil), [.profileNotActive])
        XCTAssertEqual(reasons(scoped, profile: "work"), [])
    }

    func testReasonsAreListedInTheOrderTheyAreChecked() {
        var rule = Rule(id: "r", action: .allow)
        rule.enabled = false
        rule.groupID = "list"
        rule.profileID = "work"
        rule.lifetime = Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(-1))
        XCTAssertEqual(
            reasons(rule, groups: [RuleGroup(id: "list", enabled: false)], filter: false, profile: "home"),
            [.filterOff, .ruleDisabled, .groupDisabled, .profileNotActive, .expired])
    }

    /// Row 19: a date rule is live while the deadline is not earlier than now, so a deadline equal to now is still live.
    func testADateRuleIsLiveUntilItsDeadlineIsEarlierThanNow() {
        var rule = Rule(id: "r", action: .allow)
        rule.lifetime = Lifetime(.untilDate, deadline: Self.now)
        XCTAssertEqual(reasons(rule), [])
        XCTAssertEqual(reasons(rule, at: Self.now.addingTimeInterval(0.001)), [.expired])
    }

    func testALifetimeBoundToAProcessLoginOrBootIsNotJudgedWithoutItsFact() {
        for kind in [LifetimeKind.untilProcessExit, .untilLogout, .untilRestart, .untilLogin, .once, .forever] {
            var rule = Rule(id: "r", action: .allow)
            rule.lifetime = Lifetime(kind, token: "t")
            XCTAssertEqual(reasons(rule), [], "\(kind)")
        }
    }

    /// The matcher asks the same predicates, so what is inactive here does not match a flow either.
    func testTheEngineAgreesWithTheReasons() throws {
        var group = RuleGroup(id: "list")
        group.disabledInProfiles = ["work"]
        var rule = Rule(id: "r", action: .deny, destination: Destination(.domain, "example.com"))
        rule.groupID = "list"
        var other = rule
        other.id = "other"
        other.groupID = nil
        other.profileID = "home"
        for profile in ["work", "home", nil] as [String?] {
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
                XCTAssertEqual(decision.matchingRuleIDs.contains(candidate.id), active, "\(candidate.id) in \(profile ?? "no profile")")
            }
        }
    }
}
