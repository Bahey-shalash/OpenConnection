import Foundation
import Testing
@testable import PolicyCore

/// Lifetimes, expiry and the events that remove token rules.
extension PolicyEngineTests {
    @Test("until login follows its session and once is not a Little Snitch lifetime")
    func untilLoginFollowsItsSessionAndOnceIsNotALittleSnitchLifetime() throws {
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
    // MARK: Imported value limits
}
