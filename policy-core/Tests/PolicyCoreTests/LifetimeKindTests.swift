import Foundation
import Testing
@testable import PolicyCore

/// `LifetimeKind`: which kinds carry a token (OCP-CORE-03, SRP-MDL-05), the vendor's stored values and the raw strings. Verdict on
/// `.untilLogin`: a distinct stored value (3) that no menu offers (`private research notes` section 1,
/// `private research notes`).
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
        "the stored value of a kind matches the vendor table",
        arguments: [
            (LifetimeKind.forever, 0 as Int?), (.untilProcessExit, 1), (.untilDate, 2), (.untilLogin, 3), (.untilLogout, 4), (.untilRestart, 5),
            (.once, nil)
        ])
    func storedValueOfAKindMatchesTheVendorTable(kind: LifetimeKind, value: Int?) {
        #expect(kind.vendorStoredValue == value)
        if let value { #expect(LifetimeKind(vendorStoredValue: value) == kind) }
    }

    @Test("a stored value outside the vendor table is refused and the six values are distinct")
    func storedValueOutsideTheVendorTableIsRefusedAndTheSixValuesAreDistinct() {
        #expect(LifetimeKind(vendorStoredValue: 6) == nil)
        #expect(LifetimeKind(vendorStoredValue: -1) == nil)
        #expect(Set(Self.all.compactMap(\.vendorStoredValue)).count == 6, "six distinct stored values")
    }

    @Test("raw strings and token requirements are unchanged and until login is still collected when a client connects")
    func rawStringsAndTokenRequirementsAreUnchangedAndUntilLoginIsStillCollectedWhenAClientConnects() throws {
        #expect(try String(data: JSONEncoder().encode([LifetimeKind.untilLogin]), encoding: .utf8) == "[\"untilLogin\"]")
        #expect(
            try JSONDecoder().decode(
                [LifetimeKind].self, from: Data("[\"untilLogout\",\"untilRestart\",\"untilDate\",\"untilProcessExit\",\"once\",\"forever\"]".utf8))
                == [.untilLogout, .untilRestart, .untilDate, .untilProcessExit, .once, .forever])
        // untilLogin still needs a token and is still collected when a client connects (spec row 19).
        var rule = Rule(id: "login", action: .allow)
        rule.lifetime = Lifetime(.untilLogin, token: "s")
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        #expect(engine.apply(.clientConnected) == ["login"])
        rule.lifetime = Lifetime(.untilLogin)
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [rule])) }
        for kind in [LifetimeKind.untilProcessExit, .untilLogout, .untilRestart, .untilLogin] { #expect(kind.requiresToken) }
        for kind in [LifetimeKind.forever, .untilDate, .once] { #expect(!kind.requiresToken) }
    }
}
