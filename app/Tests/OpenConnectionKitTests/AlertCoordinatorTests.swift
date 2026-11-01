import PortsTestSupport
import XCTest
import TrafficStats
import PolicyCore
import PolicyService
@testable import OpenConnectionKit
import PolicyWire

@MainActor final class AlertCoordinatorTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    private func make(_ requests: [AlertRequest], store: RuleStore? = nil) async -> (AlertCoordinator, FakeSource, RuleStore, ManualClock) {
        let clock = ManualClock()
        let store = store ?? makeStore(clock)
        let source = FakeSource(requests)
        let c = AlertCoordinator()
        c.context.source = source
        c.context.authoring = store.repository
        c.context.clock = clock
        c.context.settings = { store.settings.alert }
        c.context.activeProfileID = { store.activeProfileID }
        await c.refresh()
        return (c, source, store, clock)
    }
    func testAllowForeverSavesHostRuleAndAnswersService() async throws {
        let req = sampleRequest()
        let (c, source, store, _) = await make([req])
        XCTAssertEqual(c.queue.current?.id, req.id)
        c.queue.choice.scope = .host
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        let answers = await source.answers
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers[0].1, .allow)
        XCTAssertTrue(c.queue.pending.isEmpty)
        let rule = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(rule.action, .allow)
        XCTAssertEqual(rule.destination?.kind, .host)
        XCTAssertEqual(rule.destination?.value, "files.example.org")
        XCTAssertEqual(rule.process?.codeIdentifier, "com.example.curl")
        XCTAssertEqual(rule.process?.teamIdentifier, "ABCDE12345")
        XCTAssertNil(rule.lifetime)
        XCTAssertNil(rule.ports)
        XCTAssertEqual(rule.direction, .outgoing)
    }
    func testOnceSavesNoRule() async {
        let (c, _, store, _) = await make([sampleRequest()])
        c.queue.choice.lifetime = .once
        await c.submit(.deny)
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertTrue(c.queue.pending.isEmpty)
    }
    func testScopesAndPortDetail() async throws {
        let (c, _, store, _) = await make([sampleRequest(), sampleRequest(host: nil)])
        c.queue.choice.scope = .domain
        c.queue.choice.lifetime = .forever
        c.queue.choice.portDetail = .specificPortAndProtocol
        await c.submit(.deny)
        let r = try XCTUnwrap(store.rules.first)
        XCTAssertEqual(r.destination?.kind, .domain)
        XCTAssertEqual(r.destination?.value, "example.org")
        XCTAssertEqual(RuleDraft.formatPorts(r.ports), "443")
        XCTAssertEqual(r.transport, .tcp)
        // Second request has no hostname, so the host scope falls back to the IP and "domain" is not offered.
        XCTAssertFalse(AlertRuleBuilder.scopes(for: c.queue.current!).contains(.domain))
        c.queue.choice.scope = .host
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertEqual(store.rules.last?.destination?.kind, .ip)
        XCTAssertEqual(store.rules.last?.destination?.value, "203.0.113.7")
    }
    func testLifetimeTokensAndDates() throws {
        let req = sampleRequest()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func rule(_ l: LifetimeOption) throws -> Rule? {
            var ch = AlertChoice()
            ch.lifetime = l
            return try AlertRuleBuilder.rule(for: req, action: .allow, choice: ch, activeProfileID: nil, now: now)
        }
        XCTAssertEqual(try rule(.untilQuit)?.lifetime?.kind, .untilProcessExit)
        XCTAssertEqual(try rule(.untilQuit)?.lifetime?.token, "inst-1")
        XCTAssertEqual(try rule(.untilLogout)?.lifetime?.token, "sess-1")
        XCTAssertEqual(try rule(.untilRestart)?.lifetime?.token, "boot-1")
        XCTAssertEqual(try rule(.duration(600))?.lifetime?.deadline, now.addingTimeInterval(600))
        XCTAssertEqual(try rule(.duration(30 * 86_400))?.lifetime?.deadline, now.addingTimeInterval(30 * 86_400))
        XCTAssertNil(try rule(.once))
        let noToken = sampleRequest(instance: nil, session: nil, boot: nil)
        XCTAssertFalse(AlertRuleBuilder.lifetimes(for: noToken).contains(.untilQuit))
        var ch = AlertChoice()
        ch.lifetime = .untilQuit
        XCTAssertThrowsError(try AlertRuleBuilder.rule(for: noToken, action: .allow, choice: ch, activeProfileID: nil, now: now))
        XCTAssertThrowsError(try AlertRuleBuilder.rule(for: req, action: .ask, choice: ch, activeProfileID: nil, now: now))
    }
    func testProfileScope() throws {
        var ch = AlertChoice()
        ch.lifetime = .forever
        ch.onlyInActiveProfile = true
        let r = try AlertRuleBuilder.rule(for: sampleRequest(), action: .allow, choice: ch, activeProfileID: "work", now: Date())
        XCTAssertEqual(r?.profileID, "work")
    }
    func testServiceFailureKeepsPromptAndSavesNothing() async {
        let (c, source, store, _) = await make([sampleRequest()])
        await source.setFail(true)
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertEqual(c.queue.pending.count, 1)
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertTrue(c.status.contains("did not confirm"))
    }
    func testLockedStoreStillSendsVerdictAndReports() async {
        let clock = ManualClock()
        let store = makeStore(clock)
        store.settings.security.allowRuleEditing = false
        let (c, source, _, _) = await make([sampleRequest()], store: store)
        c.queue.choice.lifetime = .forever
        await c.submit(.deny)
        let n = await source.answers.count
        XCTAssertEqual(n, 1)
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertTrue(c.status.contains("rule was not saved"))
    }
    func testQueueOrderingAndNewDefaultsPerAlert() async {
        let a = sampleRequest(host: "a.example.com")
        let b = sampleRequest(host: "b.example.com")
        let (c, _, store, _) = await make([a, b])
        store.settings.alert.defaultLifetime = .forever
        XCTAssertEqual(c.queue.current?.id, a.id)
        XCTAssertEqual(c.queue.queuedBehind, 1)
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        XCTAssertEqual(c.queue.current?.id, b.id)
        XCTAssertEqual(c.queue.choice.lifetime, .forever, "the next alert starts from the configured defaults, not the last choice")
    }
    func testTimeoutDeniesAndSavesAnUntilQuitRule() async {
        let (c, source, store, _) = await make([sampleRequest()], store: nil)
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 3
        store.settings.alert.timeoutAction = .deny
        c.dismissCurrent()
        c.enqueue(sampleRequest())
        XCTAssertEqual(c.countdown.remainingSeconds, 3)
        await c.tick()
        await c.tick()
        XCTAssertEqual(c.countdown.remainingSeconds, 1)
        XCTAssertTrue(c.queue.pending.count == 1)
        await c.tick()
        XCTAssertEqual(c.autoDecisions.count, 1)
        XCTAssertEqual(c.autoDecisions.first?.action, .deny)
        XCTAssertTrue(c.queue.pending.isEmpty)
        let denied = await source.answers.map(\.1)
        XCTAssertEqual(denied, [.deny])
        XCTAssertEqual(store.rules.count, 1, "an automatic answer saves an Until Quit rule, like the timer's origin")
        XCTAssertEqual(store.rules.first?.lifetime?.kind, .untilProcessExit)
        XCTAssertEqual(store.rules.first?.action, .deny)
    }
    func testTimeoutCancelAndCountdownCancellation() async {
        let (c, _, store, _) = await make([sampleRequest()])
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutAction = .cancel
        store.settings.alert.timeoutSeconds = 2
        c.dismissCurrent()
        c.enqueue(sampleRequest())
        c.countdown.cancel()
        XCTAssertNil(c.countdown.remainingSeconds)
        await c.tick()
        XCTAssertEqual(c.queue.pending.count, 1)
        c.dismissCurrent()
        c.enqueue(sampleRequest())
        await c.tick()
        await c.tick()
        XCTAssertTrue(c.queue.pending.isEmpty)
    }
    func testPromptConversionKeepsVerifiedAndAssertedNamesSeparate() throws {
        var flow = Flow(
            id: "f1", process: ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.example.curl", teamIdentifier: "T123456789", instanceID: "i"),
            userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "198.51.100.4", remotePort: 8443, verifiedHostnames: nil,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.assertedHostname = "claimed.example.com"
        flow.loginSessionID = "audit-session:7"
        let principal = AgentPrincipal(userID: 501, sessionID: "audit-session:7")
        let json: [String: Any] = [
            "token": UUID().uuidString, "flow": try JSONSerialization.jsonObject(with: JSONEncoder().encode(flow)),
            "principal": try JSONSerialization.jsonObject(with: JSONEncoder().encode(principal)), "hideFromMonitor": false
        ]
        let prompt = try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: json))
        let request = AlertRequest(prompt: prompt)
        XCTAssertTrue(request.verifiedHostnames.isEmpty)
        XCTAssertEqual(request.assertedHostname, "claimed.example.com")
        XCTAssertEqual(request.displayHost, "198.51.100.4", "an asserted name is never shown as the destination")
        XCTAssertEqual(request.remotePort, 8443)
        XCTAssertEqual(request.loginSessionID, "audit-session:7")
        XCTAssertEqual(request.processInstanceID, "i")
        XCTAssertEqual(AlertRuleBuilder.summary(for: request), "curl wants to connect to 198.51.100.4 on port 8443")
    }
    func testRoutingSourceSendsSimulatedAnswersLocally() async throws {
        let router = RoutingPromptSource()
        let service = FakeSource([sampleRequest(host: "svc.example.com")])
        router.setService(service)
        let local = sampleRequest(host: "sim.example.com")
        await router.simulated.enqueue(local)
        let all = try await router.fetchRequests()
        XCTAssertEqual(all.count, 2)
        try await router.respond(to: local, action: .deny)
        let a1 = await router.simulated.answered.count
        let a2 = await service.answers.count
        XCTAssertEqual(a1, 1)
        XCTAssertEqual(a2, 0)
        try await router.respond(to: all[0], action: .allow)
        let a3 = await service.answers.count
        XCTAssertEqual(a3, 1)
        router.setService(nil)
        do {
            try await router.respond(to: sampleRequest(), action: .allow)
            XCTFail("expected failure")
        } catch {}
    }
}
