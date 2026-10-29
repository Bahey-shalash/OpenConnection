import Foundation
import XCTest
@testable import PolicyCore

/// The lifetime facts `PolicyCore` owns for the engine, the daemon sweep and the app (OCP-CORE-03, SRP-MDL-05): which kinds carry a token,
/// when a date has passed, and which lifetimes end by themselves.
final class LifetimeRuleTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 2_000)
    private let all: [LifetimeKind] = [.forever, .once, .untilDate, .untilProcessExit, .untilLogout, .untilRestart, .untilLogin]

    func testTokenBindingIsTheOneTableOfWhichLifetimesCarryAToken() {
        let expected: [LifetimeKind: LifetimeTokenBinding?] = [
            .forever: nil, .once: nil, .untilDate: nil, .untilProcessExit: .processInstance, .untilLogout: .loginSession, .untilLogin: .loginSession,
            .untilRestart: .boot
        ]
        for kind in all {
            XCTAssertEqual(kind.tokenBinding, expected[kind]!, "\(kind)")
            XCTAssertEqual(kind.requiresToken, expected[kind]! != nil, "\(kind)")
        }
    }

    func testTheValidatorRejectsATokenLifetimeWithoutItsTokenAndOnlyThose() {
        for kind in all {
            var rule = Rule(id: "r", action: .allow)
            rule.lifetime = Lifetime(kind, deadline: kind == .untilDate ? Self.now : nil)
            XCTAssertEqual((try? PolicyValidator.validate(Policy(rules: [rule]))) == nil, kind.requiresToken, "\(kind)")
            rule.lifetime?.token = "t"
            XCTAssertNotNil(try? PolicyValidator.validate(Policy(rules: [rule])), "\(kind)")
        }
    }

    func testTheDaemonSweepRemovesEveryTokenLifetimeAndOnlyExpiredDates() throws {
        var rules: [Rule] = []
        for kind in all {
            var rule = Rule(id: "\(kind)", action: .allow)
            rule.lifetime = Lifetime(kind, deadline: kind == .untilDate ? Self.now.addingTimeInterval(-1) : nil, token: kind.requiresToken ? "t" : nil)
            rules.append(rule)
        }
        var engine = try PolicyEngine(policy: Policy(rules: rules))
        XCTAssertEqual(engine.apply(.daemonSweep(now: Self.now)), ["untilDate", "untilLogin", "untilLogout", "untilProcessExit", "untilRestart"])
    }

    /// Row 19: a deadline equal to now is still live; the engine, the sweep and the app's checks all read this one test.
    func testADateHasPassedOnlyWhenItIsEarlierThanNow() {
        let lifetime = Lifetime(.untilDate, deadline: Self.now)
        XCTAssertFalse(lifetime.hasExpired(at: Self.now))
        XCTAssertFalse(lifetime.hasExpired(at: Self.now.addingTimeInterval(-1)))
        XCTAssertTrue(lifetime.hasExpired(at: Self.now.addingTimeInterval(0.001)))
        XCTAssertFalse(Lifetime(.untilDate).hasExpired(at: .distantFuture), "no date, nothing to pass")
        for kind in all where kind != .untilDate {
            XCTAssertFalse(Lifetime(kind, deadline: .distantPast, token: "t").hasExpired(at: .distantFuture), "\(kind) has no date")
        }
    }

    func testTheEngineSweepAndTheMatcherAgreeWithHasExpired() throws {
        for offset in [-1.0, 0, 1] {
            let lifetime = Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(offset))
            var rule = Rule(id: "r", action: .allow)
            rule.lifetime = lifetime
            var engine = try PolicyEngine(policy: Policy(rules: [rule]))
            let facts = LifetimeFacts(now: Self.now, processInstanceID: nil, loginSessionID: nil, bootID: nil, once: .live)
            XCTAssertEqual(RuleMatcher.lifetimeInEffect(lifetime, of: "r", facts), !lifetime.hasExpired(at: Self.now), "offset \(offset)")
            XCTAssertEqual(engine.apply(.timeAdvanced(to: Self.now)) == ["r"], lifetime.hasExpired(at: Self.now), "offset \(offset)")
        }
    }

    func testOnlyForeverIsPermanent() {
        for kind in all { XCTAssertEqual(Lifetime(kind).isTemporary, kind != .forever, "\(kind)") }
    }
}
