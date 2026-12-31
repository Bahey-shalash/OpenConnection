import Foundation
import Testing
@testable import PolicyCore

/// `LifetimeKind`: which kinds carry a token, Little Snitch's stored values and the raw strings. `.untilLogin` is a distinct
/// stored value (3) that no menu offers.
struct LifetimeKindTests {
    static let all: [LifetimeKind] = [.forever, .once, .untilDate, .untilProcessExit, .untilLogout, .untilRestart, .untilLogin]

    private static let bindings: [LifetimeKind: LifetimeTokenBinding?] = [
        .forever: nil, .once: nil, .untilDate: nil, .untilProcessExit: .processInstance, .untilLogout: .loginSession, .untilLogin: .loginSession,
        .untilRestart: .boot
    ]

    @Test("the token binding is the one table of which lifetimes carry a token", arguments: LifetimeKindTests.all)
    func tokenBindingIsTheOneTableOfWhichLifetimesCarryAToken(kind: LifetimeKind) throws {
        let expected = try #require(Self.bindings[kind])
        #expect(kind.tokenBinding == expected, "the binding")
        #expect(kind.requiresToken == (expected != nil), "the token requirement")
    }

    @Test(
        "the stored value of a kind matches the table",
        arguments: [
            (LifetimeKind.forever, 0 as Int?), (.untilProcessExit, 1), (.untilDate, 2), (.untilLogin, 3), (.untilLogout, 4), (.untilRestart, 5),
            (.once, nil)
        ])
    func storedValueOfAKindMatchesTheTable(kind: LifetimeKind, value: Int?) {
        #expect(kind.vendorStoredValue == value)
        if let value { #expect(LifetimeKind(vendorStoredValue: value) == kind) }
    }

    @Test("a stored value outside the table is refused and the six values are distinct")
    func storedValueOutsideTheTableIsRefusedAndTheSixValuesAreDistinct() {
        #expect(LifetimeKind(vendorStoredValue: 6) == nil)
        #expect(LifetimeKind(vendorStoredValue: -1) == nil)
        #expect(Set(Self.all.compactMap(\.vendorStoredValue)).count == 6, "six distinct stored values")
    }

    @Test("raw strings and token requirements are unchanged and until login still needs a token")
    func rawStringsAndTokenRequirementsAreUnchangedAndUntilLoginStillNeedsAToken() throws {
        #expect(try String(data: JSONEncoder().encode([LifetimeKind.untilLogin]), encoding: .utf8) == "[\"untilLogin\"]")
        #expect(
            try JSONDecoder().decode(
                [LifetimeKind].self, from: Data("[\"untilLogout\",\"untilRestart\",\"untilDate\",\"untilProcessExit\",\"once\",\"forever\"]".utf8))
                == [.untilLogout, .untilRestart, .untilDate, .untilProcessExit, .once, .forever])
        // untilLogin still needs a token.
        var rule = Rule(id: "login", action: .allow)
        rule.lifetime = Lifetime(.untilLogin, token: "s")
        #expect(throws: Never.self) { try PolicyEngine(policy: Policy(rules: [rule])) }
        rule.lifetime = Lifetime(.untilLogin)
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [rule])) }
        for kind in [LifetimeKind.untilProcessExit, .untilLogout, .untilRestart, .untilLogin] { #expect(kind.requiresToken) }
        for kind in [LifetimeKind.forever, .untilDate, .once] { #expect(!kind.requiresToken) }
    }
}
