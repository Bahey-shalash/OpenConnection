import Foundation
import XCTest
@testable import PolicyCore

/// `RuleMatcher.lifetimeInEffect`, the one lifetime test for flows and DNS queries, and the engine's decide-then-commit split
/// (`PolicyEngine.decide` records nothing; `evaluate` commits the once-rule through `LifetimeLedger`).
final class RuleMatcherTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_000)

    private func live(_ lifetime: Lifetime, _ facts: LifetimeFacts) -> Bool { RuleMatcher.lifetimeInEffect(lifetime, of: "r", facts) }

    func testAFlowNeedsTheFactEveryTokenNames() {
        let flow = LifetimeFacts(now: Self.now, processInstanceID: "pid", loginSessionID: nil, bootID: "boot", once: .liveUnless(consumed: []))
        XCTAssertTrue(live(Lifetime(.untilProcessExit, token: "pid"), flow))
        XCTAssertFalse(live(Lifetime(.untilProcessExit, token: "other"), flow))
        XCTAssertFalse(live(Lifetime(.untilLogout, token: "session"), flow))
        XCTAssertTrue(live(Lifetime(.untilRestart, token: "boot"), flow))
        XCTAssertTrue(live(Lifetime(.untilDate, deadline: Self.now), flow))
        XCTAssertFalse(live(Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(-1)), flow))
        XCTAssertTrue(live(Lifetime(.once), flow))
        XCTAssertFalse(RuleMatcher.lifetimeInEffect(Lifetime(.once), of: "r", LifetimeFacts(Flow.sample, consumedOnceRules: ["r"])))
    }

    func testADNSQueryBlocksOnlyOnFactsItHasAndKeepsAnAllowItCannotRuleOut() {
        let deny = LifetimeFacts(now: Self.now, processInstanceID: nil, loginSessionID: nil, bootID: nil, once: .ended)
        let allow = LifetimeFacts(now: Self.now, processInstanceID: nil, loginSessionID: nil, bootID: nil, once: .live, missingTokenIsLive: true)
        for lifetime in [Lifetime(.untilProcessExit, token: "pid"), Lifetime(.untilLogin, token: "s"), Lifetime(.untilRestart, token: "b"), Lifetime(.once)] {
            XCTAssertFalse(live(lifetime, deny), "\(lifetime.kind)")
            XCTAssertTrue(live(lifetime, allow), "\(lifetime.kind)")
        }
        let ended = Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(-1))
        XCTAssertFalse(live(ended, deny))
        XCTAssertFalse(live(ended, allow))
    }

    func testDecideRecordsNothingAndEvaluateCommitsTheOnceRule() throws {
        var once = Rule(id: "once", action: .allow)
        once.lifetime = Lifetime(.once)
        var engine = try PolicyEngine(policy: Policy(rules: [once]))
        let flow = Flow.sample
        XCTAssertEqual(engine.decide(flow).consumes, "once")
        XCTAssertEqual(engine.decide(flow).consumes, "once")
        XCTAssertEqual(engine.evaluate(flow).ruleID, "once")
        var other = flow
        other.id = "g"
        XCTAssertNil(engine.decide(other).consumes)
        XCTAssertEqual(engine.evaluate(other).action, .ask)
        XCTAssertEqual(engine.evaluate(flow).ruleID, "once", "a repeat of the consuming flow is answered the same way")
    }
}

private extension Flow {
    static let sample = Flow(
        id: "f", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.9",
        remotePort: 443, verifiedHostnames: ["example.com"], timestamp: RuleMatcherTests.now)
}
