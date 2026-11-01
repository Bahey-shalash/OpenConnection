import Foundation
import Testing
@testable import PolicyCore

/// Spec row 19: lifetimes, expiry and the events that remove token rules.
extension PolicyEngineTests {
    @Test("until login follows its session and once is not a vendor lifetime")
    func untilLoginFollowsItsSessionAndOnceIsNotAVendorLifetime() throws {
        var rule = Rule(id: "login", action: .allow)
        rule.lifetime = Lifetime(.untilLogin, token: "session-1")
        var input = rowFlow()
        input.loginSessionID = "session-1"
        var e = try makeEngine([rule])
        #expect(e.evaluate(input).action == .allow)
        input.loginSessionID = "session-2"
        #expect(e.evaluate(input).action == .ask)
        rule.lifetime = Lifetime(.untilLogin)
        #expect(throws: (any Error).self) { try makeEngine([rule]) }
        #expect(!LifetimeKind.once.isVendorLifetime)
        for kind in [LifetimeKind.forever, .untilDate, .untilProcessExit, .untilLogout, .untilRestart, .untilLogin] { #expect(kind.isVendorLifetime) }
    }
    @Test("expiry is removal")
    func expiryIsRemoval() throws {
        func rule(_ id: String, _ lifetime: Lifetime?) -> Rule {
            var r = Rule(id: id, action: .allow)
            r.lifetime = lifetime
            return r
        }
        let t = Date(timeIntervalSince1970: 1000)
        var e = try makeEngine([
            rule("early", Lifetime(.untilDate, deadline: t)), rule("late", Lifetime(.untilDate, deadline: t.addingTimeInterval(60))), rule("forever", nil)
        ])
        #expect(e.nextExpiry == t)
        #expect(e.apply(.timeAdvanced(to: t)) == [], "a rule whose deadline equals now is still live")
        #expect(e.apply(.timeAdvanced(to: t.addingTimeInterval(1))) == ["early"])
        #expect(e.nextExpiry == t.addingTimeInterval(60))
        #expect(e.apply(.timeAdvanced(to: t.addingTimeInterval(61))) == ["late"])
        #expect(e.nextExpiry == nil)
        var input = rowFlow()
        input.timestamp = t
        #expect(e.evaluate(input).ruleID == "forever")
    }
    @Test("token lifetimes are removed by their event and the sweep")
    func tokenLifetimesAreRemovedByTheirEventAndTheSweep() throws {
        func rule(_ id: String, _ kind: LifetimeKind, _ token: String? = nil, deadline: Date? = nil) -> Rule {
            var r = Rule(id: id, action: .allow)
            r.lifetime = Lifetime(kind, deadline: deadline, token: token)
            return r
        }
        let rules = [
            rule("quit", .untilProcessExit, "p1"), rule("quit2", .untilProcessExit, "p2"), rule("login", .untilLogin, "s"), rule("logout", .untilLogout, "s"),
            rule("restart", .untilRestart, "b"),
            rule("date", .untilDate, deadline: Date(timeIntervalSince1970: 50)), rule("once", .once), Rule(id: "forever", action: .allow)
        ]
        var e = try makeEngine(rules)
        #expect(e.apply(.processExited(instanceID: "p1")) == ["quit"])
        #expect(e.apply(.loggedOut(sessionID: "other")) == [])
        #expect(e.apply(.loggedOut(sessionID: "s")) == ["logout"])
        #expect(e.apply(.clientConnected) == ["login"])
        #expect(e.apply(.restarted) == ["restart"])
        e = try makeEngine(rules)
        #expect(e.apply(.daemonSweep(now: Date(timeIntervalSince1970: 100))) == ["date", "login", "logout", "quit", "quit2", "restart"])
        #expect(e.apply(.daemonSweep(now: Date(timeIntervalSince1970: 100))) == [])
    }

    // MARK: Rows 5, 16 and 17
}
