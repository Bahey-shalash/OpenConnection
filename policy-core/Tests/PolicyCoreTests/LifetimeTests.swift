import Foundation
import Testing
@testable import PolicyCore

/// `Lifetime`: when a date has passed and which lifetimes end by themselves. The engine, the daemon sweep and the app all read the same
/// test (OCP-CORE-03, SRP-MDL-05).
struct LifetimeTests {
    static let now = Date(timeIntervalSince1970: 2_000)

    /// Row 19: a deadline equal to now is still live; the engine, the sweep and the app's checks all read this one test.
    @Test("a date has passed only when it is earlier than now")
    func dateHasPassedOnlyWhenItIsEarlierThanNow() {
        let lifetime = Lifetime(.untilDate, deadline: Self.now)
        #expect(!lifetime.hasExpired(at: Self.now))
        #expect(!lifetime.hasExpired(at: Self.now.addingTimeInterval(-1)))
        #expect(lifetime.hasExpired(at: Self.now.addingTimeInterval(0.001)))
        #expect(!Lifetime(.untilDate).hasExpired(at: .distantFuture), "no date, nothing to pass")
        for kind in LifetimeKindTests.all where kind != .untilDate {
            #expect(!Lifetime(kind, deadline: .distantPast, token: "t").hasExpired(at: .distantFuture), "\(kind) has no date")
        }
    }

    @Test("the engine sweep and the matcher agree with has-expired", arguments: [-1.0, 0, 1])
    func engineSweepAndTheMatcherAgreeWithHasExpired(offset: Double) throws {
        let lifetime = Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(offset))
        var rule = Rule(id: "r", action: .allow)
        rule.lifetime = lifetime
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        let facts = LifetimeFacts(now: Self.now, processInstanceID: nil, loginSessionID: nil, bootID: nil, once: .live)
        #expect(RuleMatcher.lifetimeInEffect(lifetime, of: "r", facts) == !lifetime.hasExpired(at: Self.now), "the matcher")
        #expect((engine.apply(.timeAdvanced(to: Self.now)) == ["r"]) == lifetime.hasExpired(at: Self.now), "the sweep")
    }

    @Test("only forever is permanent", arguments: LifetimeKindTests.all)
    func onlyForeverIsPermanent(kind: LifetimeKind) {
        #expect(Lifetime(kind).isTemporary == (kind != .forever))
    }
}
