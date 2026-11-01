import PortsTestSupport
import XCTest
import PolicyCore
import PolicyService
import AgentClient
import TrafficStats
@testable import OpenConnectionKit
import PolicyWire

// MARK: maintenance and suggestions

@MainActor final class MaintenanceTests: XCTestCase {
    func testInvalidNoIdentityRedundantAndUnused() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var gone = domainRule(.allow, "a.example.com", process: "/Applications/Gone.app/Contents/MacOS/Gone", id: "gone")
        gone.ports = nil
        try store.add(gone)
        var signed = domainRule(.allow, "b.example.com", id: "signed")
        signed.process = IdentityPattern(codeIdentifier: "com.example.b", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        try store.add(signed)
        try store.add(domainRule(.allow, "dup.example.com", id: "dup1"))
        clock.advance(by: 10)
        try store.add(domainRule(.allow, "dup.example.com", id: "dup2"))
        func ids(_ k: MaintenanceKind, period: UnusedPeriod = .week) -> [String] {
            RuleQuery.rules(in: store.repository, item: .maintenance(k), unusedPeriod: period, fileExists: { $0.contains("Present") }).map(\.id).sorted()
        }
        XCTAssertEqual(ids(.invalid), ["gone"])
        XCTAssertEqual(ids(.noIdentityCheck), ["gone"], "path-only rules")
        XCTAssertEqual(ids(.redundant), ["dup2"], "the newer of two identical rules")
        XCTAssertEqual(ids(.unused), [], "all created just now")
        clock.advance(by: 40 * 86_400)
        store.recordUse(ruleID: "signed")
        XCTAssertEqual(Set(ids(.unused, period: .month)), ["gone", "dup1", "dup2"], "a month without use; the signed rule was just used")
        XCTAssertEqual(ids(.unused, period: .threeMonths), [])
        XCTAssertEqual(RuleQuery.count(in: store.repository, item: .maintenance(.redundant), fileExists: { _ in true }), 1)
    }
    func testExpiredTemporaryRulesBecomeSuggestionsAndCanBeMadePermanent() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var r = domainRule(.allow, "temp.example.com", id: "t")
        r.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60))
        try store.add(r)
        XCTAssertTrue(RuleQuery.rules(in: store.repository, item: .suggestion(.expiredTemporary)).isEmpty)
        clock.advance(by: 120)
        XCTAssertEqual(try store.removeExpiredRules(), 1)
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .suggestion(.expiredTemporary)).map(\.id), ["t"])
        XCTAssertTrue(store.rules.isEmpty)
        let permanent = try store.repository.makeExpiredPermanent("t")
        XCTAssertNil(permanent.lifetime)
        XCTAssertNotEqual(permanent.id, "t")
        XCTAssertEqual(store.rules.count, 1)
        XCTAssertTrue(store.expiredTemporary.isEmpty)
        XCTAssertThrowsError(try store.repository.makeExpiredPermanent("t"))
        var r2 = domainRule(.deny, "x.example.com", id: "u")
        r2.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(1))
        try store.add(r2)
        clock.advance(by: 5)
        _ = try store.removeExpiredRules()
        store.repository.dismissExpired("u")
        XCTAssertTrue(store.expiredTemporary.isEmpty)
    }
    func testAlertTimeoutRulesAreMarked() async throws {
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 1
        store.settings.alert.timeoutAction = .allow
        let c = AlertCoordinator()
        let source = FakeSource([sampleRequest()])
        c.context.source = source
        c.context.authoring = store.repository
        c.context.settings = { store.settings.alert }
        await c.refresh()
        await c.tick()
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .suggestion(.alertTimeout)).count, 1, "the timer's rule is in the Alert Timeout suggestions")
        // A rule the user made by hand is not.
        let c2 = AlertCoordinator()
        c2.context.source = FakeSource([sampleRequest(host: "b.example.org")])
        c2.context.authoring = store.repository
        c2.context.settings = { store.settings.alert }
        await c2.refresh()
        c2.countdown.cancel()
        c2.queue.choice.lifetime = .forever
        await c2.submit(.allow)
        XCTAssertEqual(store.rules.count, 2)
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .suggestion(.alertTimeout)).count, 1)
    }
}
