import Foundation
import Testing
@testable import PolicyCore

/// `RuleMatcher.lifetimeInEffect`, the one lifetime test for flows and DNS queries.
struct RuleMatcherTests {
    static let now = Date(timeIntervalSince1970: 1_000)

    private func live(_ lifetime: Lifetime, _ facts: LifetimeFacts) -> Bool { RuleMatcher.lifetimeInEffect(lifetime, of: "r", facts) }

    @Test("a flow needs the fact every token names")
    func aFlowNeedsTheFactEveryTokenNames() {
        let flow = LifetimeFacts(now: Self.now, processInstanceID: "pid", loginSessionID: nil, bootID: "boot", once: .liveUnless(consumed: []))
        #expect(live(Lifetime(.untilProcessExit, token: "pid"), flow))
        #expect(!live(Lifetime(.untilProcessExit, token: "other"), flow))
        #expect(!live(Lifetime(.untilLogout, token: "session"), flow))
        #expect(live(Lifetime(.untilRestart, token: "boot"), flow))
        #expect(live(Lifetime(.untilDate, deadline: Self.now), flow))
        #expect(!live(Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(-1)), flow))
        #expect(live(Lifetime(.once), flow))
        #expect(!RuleMatcher.lifetimeInEffect(Lifetime(.once), of: "r", LifetimeFacts(Flow.sample, consumedOnceRules: ["r"])))
    }

    private static let denyFacts = LifetimeFacts(now: now, processInstanceID: nil, loginSessionID: nil, bootID: nil, once: .ended)
    private static let allowFacts = LifetimeFacts(
        now: now, processInstanceID: nil, loginSessionID: nil, bootID: nil, once: .live, missingTokenIsLive: true)

    @Test(
        "a DNS query blocks only on facts it has and keeps an allow it cannot rule out",
        arguments: [Lifetime(.untilProcessExit, token: "pid"), Lifetime(.untilLogin, token: "s"), Lifetime(.untilRestart, token: "b"), Lifetime(.once)])
    func dnsQueryBlocksOnlyOnFactsItHasAndKeepsAnAllowItCannotRuleOut(lifetime: Lifetime) {
        #expect(!live(lifetime, Self.denyFacts), "a deny")
        #expect(live(lifetime, Self.allowFacts), "an allow")
    }

    @Test("a DNS query never keeps a rule whose date has passed")
    func dnsQueryNeverKeepsARuleWhoseDateHasPassed() {
        let ended = Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(-1))
        #expect(!live(ended, Self.denyFacts))
        #expect(!live(ended, Self.allowFacts))
    }
}

private extension Flow {
    static let sample = Flow(
        id: "f", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.9",
        remotePort: 443, verifiedHostnames: ["example.com"], timestamp: RuleMatcherTests.now)
}
