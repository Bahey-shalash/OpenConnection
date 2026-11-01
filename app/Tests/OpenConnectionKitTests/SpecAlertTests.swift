import PortsTestSupport
import XCTest
import TrafficStats
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class SpecAlertTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    private func make(_ requests: [AlertRequest], clock: ManualClock = ManualClock(), store: RuleStore? = nil) async -> (
        AlertCoordinator, FakeSource, RuleStore, ManualClock, RecordingNotifier
    ) {
        let store = store ?? makeStore(clock)
        let source = FakeSource(requests)
        let c = AlertCoordinator()
        let n = RecordingNotifier()
        c.context.source = source
        c.context.authoring = store.repository
        c.context.clock = clock
        c.context.settings = { store.settings.alert }
        c.context.activeProfileID = { store.activeProfileID }
        c.context.notifier = n
        await c.refresh()
        return (c, source, store, clock, n)
    }

    func testScopeTokensCoverHostPortDomainLocalAndAny() {
        let r = sampleRequest(host: "www.example.org", port: 80)
        let all = AlertRuleBuilder.tokens(for: r)
        XCTAssertEqual(
            all.map(\.title),
            [
                "Only www.example.org", "Only www.example.org and port 80 TCP", "Only domain example.org", "Only domain example.org and port 80 TCP",
                "Only port 80 TCP", "Any connection"
            ])
        XCTAssertEqual(all.filter { !$0.advanced }.count, 5, "five rows show before D is pressed")
        XCTAssertEqual(all.last?.scope, .anyServer)
        let local = AlertRuleBuilder.tokens(for: sampleRequest(host: nil, port: 5353, local: true))
        XCTAssertTrue(local.contains { $0.title == "Only local network" })
        XCTAssertTrue(local.contains { $0.title == "Only 203.0.113.7" })
        var incoming = sampleRequest()
        incoming = AlertRequest(flowID: "i", processPath: "/usr/bin/x", remoteAddress: "198.51.100.1", remotePort: 22, direction: .incoming)
        XCTAssertEqual(AlertRuleBuilder.tokens(for: incoming).first?.title, "Only from 198.51.100.1")
        XCTAssertEqual(AlertRuleBuilder.summary(for: incoming), "x wants to accept an incoming connection from 198.51.100.1 on port 22")
    }
    func testSelectingATokenBuildsTheMatchingRule() async throws {
        let (c, _, store, _, _) = await make([sampleRequest(host: "www.example.org", port: 80)])
        let token = try XCTUnwrap(AlertRuleBuilder.tokens(for: c.queue.current!).first { $0.title == "Only www.example.org and port 80 TCP" })
        c.queue.select(token)
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        let r = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(r.destination?.value, "www.example.org")
        XCTAssertEqual(RuleDraft.formatPorts(r.ports), "80")
        XCTAssertEqual(r.transport, .tcp)
        XCTAssertEqual(c.queue.selectedTokenID, token.id)
    }
    func testNotesAreStoredOnTheRule() async throws {
        let (c, _, store, _, _) = await make([sampleRequest()])
        c.queue.choice.notes = "for the nightly job"
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertTrue(store.rules.first?.notes?.hasSuffix("for the nightly job") == true)
    }
    func testKeyboardAnswersAreIgnoredDuringTheFirstSecond() async {
        let clock = ManualClock()
        let (c, source, _, _, _) = await make([sampleRequest()], clock: clock)
        await c.keyboardConfirm(.allow)
        var n = await source.answers.count
        XCTAssertEqual(n, 0, "too early")
        clock.advance(by: 0.9)
        await c.keyboardConfirm(.allow)
        n = await source.answers.count
        XCTAssertEqual(n, 0)
        clock.advance(by: 0.2)
        c.queue.choice.lifetime = .once
        await c.keyboardConfirm(.deny)
        n = await source.answers.count
        XCTAssertEqual(n, 1)
    }
    func testMinimizeBadgeAndKeepMinimized() async {
        let (c, _, _, _, _) = await make([sampleRequest(host: "a.example.com"), sampleRequest(host: "b.example.com")])
        XCTAssertFalse(c.queue.isMinimized)
        c.queue.minimize()
        XCTAssertTrue(c.queue.isMinimized)
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        XCTAssertFalse(c.queue.isMinimized, "a new alert opens expanded unless Keep Minimized is on")
        c.queue.keepMinimized = true
        c.queue.minimize()
        c.queue.choice.lifetime = .once
        c.enqueue(sampleRequest(host: "c.example.com"))
        await c.submit(.deny)
        XCTAssertTrue(c.queue.isMinimized, "Keep Minimized survives the next alert")
        c.queue.restore()
        XCTAssertFalse(c.queue.isMinimized)
    }
    func testTimeoutCountsDownNotifiesAndCanBeCancelled() async {
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 2
        store.settings.alert.timeoutAction = .allow
        let (c, _, _, _, n) = await make([sampleRequest()], store: store)
        XCTAssertEqual(c.countdown.remainingSeconds, 2)
        XCTAssertEqual(c.countdown.totalSeconds, 2)
        await c.tick()
        XCTAssertEqual(c.countdown.remainingSeconds, 1)
        await c.tick()
        XCTAssertTrue(c.queue.pending.isEmpty)
        XCTAssertEqual(c.autoDecisions.first?.action, .allow)
        XCTAssertEqual(n.posted.last?.title, "Connection allowed automatically")
        c.enqueue(sampleRequest())
        c.countdown.cancel()
        await c.tick()
        await c.tick()
        XCTAssertEqual(c.queue.pending.count, 1, "Cancel Automatic Confirmation stops the timer")
    }
    func testNotificationsOnlyWhenTheAppIsNotActiveAndEnabled() async {
        let clock = ManualClock()
        let store = makeStore(clock)
        let c = AlertCoordinator()
        let n = RecordingNotifier()
        c.context.notifier = n
        c.context.clock = clock
        c.context.settings = { store.settings.alert }
        c.context.appIsActive = { true }
        c.enqueue(sampleRequest(host: "a.example.com"))
        XCTAssertTrue(n.posted.isEmpty)
        c.context.appIsActive = { false }
        c.enqueue(sampleRequest(host: "b.example.com"))
        XCTAssertEqual(n.posted.count, 1)
        XCTAssertEqual(n.posted[0].title, "Connection alert")
        XCTAssertTrue(n.posted[0].body.contains("b.example.com"))
        c.context.notificationsEnabled = { _ in false }
        c.enqueue(sampleRequest(host: "c.example.com"))
        XCTAssertEqual(n.posted.count, 1)
    }
    func testTerminatedProcessCancelsSiblingAttempts() async {
        func req(_ host: String, _ instance: String) -> AlertRequest {
            AlertRequest(
                flowID: UUID().uuidString, processPath: "/usr/bin/curl", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: [host],
                processInstanceID: instance)
        }
        let (c, _, _, _, _) = await make([req("a.example.com", "p1"), req("b.example.com", "p1"), req("c.example.com", "p2")])
        XCTAssertFalse(c.cancellation.isTerminated(c.queue.current!))
        c.cancellation.processDidTerminate("p1")
        XCTAssertTrue(c.cancellation.isTerminated(c.queue.current!))
        XCTAssertEqual(c.cancellation.siblings(of: c.queue.current!).count, 1)
        c.cancelCurrent(all: true)
        XCTAssertEqual(c.queue.pending.count, 1)
        XCTAssertEqual(c.queue.current?.processInstanceID, "p2")
        XCTAssertTrue(c.status.contains("Cancelled 2"))
        c.enqueue(req("d.example.com", "p3"))
        c.cancellation.processDidTerminate("p2")
        c.cancelCurrent()
        XCTAssertEqual(c.queue.pending.count, 1, "single cancel leaves other processes")
    }
    func testSignatureIssueReplacesTheReplyButtonsAndDeniesByTheTimer() async throws {
        let issue = SignatureIssue(kind: .suspicious, detail: "not trusted")
        let r = AlertRequest(
            flowID: "f", processPath: "/tmp/evil", remoteAddress: "203.0.113.9", remotePort: 443, verifiedHostnames: ["x.example.net"], processInstanceID: "i",
            signatureIssue: issue)
        let (c, source, store, _, _) = await make([r])
        XCTAssertTrue(c.identity.identityPanelVisible(c.queue.current!))
        XCTAssertEqual(issue.headline, "The program's signature is not trusted.")
        XCTAssertNotNil(c.countdown.remainingSeconds, "a timer runs even though automatic confirmation is off")
        c.disableIdentityCheck()
        XCTAssertFalse(c.identity.identityPanelVisible(c.queue.current!))
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertNil(store.rules.first?.process?.codeIdentifier)
        XCTAssertEqual(store.rules.first?.process?.path, "/tmp/evil", "an unchecked program matches by path only")
        let n = await source.answers.count
        XCTAssertEqual(n, 1)
        // The timer denies an unresolved identity problem.
        let r2 = AlertRequest(
            flowID: "g", processPath: "/tmp/evil2", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i2", signatureIssue: issue)
        c.enqueue(r2)
        store.settings.alert.timeoutSeconds = 1
        for _ in 0..<40 where !c.queue.pending.isEmpty { await c.tick() }
        XCTAssertEqual(c.autoDecisions.last?.action, .deny)
    }
    func testDenyAnyConnectionMakesAnExtraHighPriorityRule() async throws {
        let r = AlertRequest(
            flowID: "f", processPath: "/tmp/evil", processCodeID: "com.example.evil", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i",
            signatureIssue: SignatureIssue(kind: .modified, detail: "changed"))
        let (c, source, store, _, _) = await make([r])
        await c.denyAnyConnection()
        let rule = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(rule.action, .deny)
        XCTAssertEqual(rule.priority, 2)
        XCTAssertNil(rule.destination)
        XCTAssertNil(rule.lifetime)
        let answers = await source.answers
        XCTAssertEqual(answers.map(\.1), [.deny])
    }
    func testAlertPriorityConnectionThenGeneralThenNewNetwork() async {
        let (c, _, _, _, _) = await make([])
        var network = true
        c.context.newNetworkPending = { network }
        XCTAssertEqual(c.queue.nextKind, .newNetwork)
        let g = GeneralAlert(title: "Daemon", message: "Cannot connect")
        c.queue.post(g)
        XCTAssertEqual(c.queue.nextKind, .general)
        c.enqueue(sampleRequest())
        XCTAssertEqual(c.queue.nextKind, .connection, "connection alerts come first")
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        XCTAssertEqual(c.queue.nextKind, .general)
        c.queue.dismissGeneral(g.id)
        XCTAssertEqual(c.queue.nextKind, .newNetwork)
        network = false
        XCTAssertNil(c.queue.nextKind)
    }
    func testInactiveDefaultsAndLifetimeKeys() async {
        let store = makeStore()
        store.settings.alert.defaultScope = .domain
        store.settings.alert.defaultLifetime = .forever
        let (c, _, _, _, _) = await make([sampleRequest(host: "www.example.org")], store: store)
        XCTAssertEqual(c.queue.choice.scope, .domain)
        XCTAssertEqual(c.queue.choice.lifetime, .forever)
        XCTAssertEqual(
            Set(AlertRuleBuilder.lifetimes(for: c.queue.current!)), Set(LifetimeOption.alertOptions), "the whole lifetime set is offered when tokens are known")
    }
}
