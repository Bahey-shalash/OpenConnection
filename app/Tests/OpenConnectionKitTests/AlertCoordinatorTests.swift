import PortsTestSupport
import TrafficStats
import PolicyCore
import PolicyService
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

@Suite(.publicSuffixList)
@MainActor struct AlertCoordinatorTests {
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

    @Test("allowing forever saves a host rule and answers the service")
    func allowingForeverSavesAHostRuleAndAnswersTheService() async throws {
        let req = sampleRequest()
        let (c, source, store, _) = await make([req])
        #expect(c.queue.current?.id == req.id)
        c.queue.choice.scope = .host
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        let answers = await source.answers
        #expect(answers.count == 1)
        #expect(answers[0].1 == .allow)
        #expect(c.queue.pending.isEmpty)
        let rule = try #require(store.rules.first)
        #expect(rule.action == .allow)
        #expect(rule.destination?.kind == .host)
        #expect(rule.destination?.value == "files.example.org")
        #expect(rule.process?.codeIdentifier == "com.example.curl")
        #expect(rule.process?.teamIdentifier == "ABCDE12345")
        #expect(rule.lifetime == nil)
        #expect(rule.ports == nil)
        #expect(rule.direction == .outgoing)
    }

    @Test("answering once saves no rule")
    func answeringOnceSavesNoRule() async {
        let (c, _, store, _) = await make([sampleRequest()])
        c.queue.choice.lifetime = .once
        await c.submit(.deny)
        #expect(store.rules.isEmpty)
        #expect(c.queue.pending.isEmpty)
    }

    @Test("the scope and the port detail decide the rule's destination and ports")
    func scopeAndPortDetailDecideTheRulesDestinationAndPorts() async throws {
        let (c, _, store, _) = await make([sampleRequest(), sampleRequest(host: nil)])
        c.queue.choice.scope = .domain
        c.queue.choice.lifetime = .forever
        c.queue.choice.portDetail = .specificPortAndProtocol
        await c.submit(.deny)
        let r = try #require(store.rules.first)
        #expect(r.destination?.kind == .domain)
        #expect(r.destination?.value == "example.org")
        #expect(RuleDraft.formatPorts(r.ports) == "443")
        #expect(r.transport == .tcp)
        // Second request has no hostname, so the host scope falls back to the IP and "domain" is not offered.
        #expect(!AlertRuleBuilder.scopes(for: c.queue.current!).contains(.domain))
        c.queue.choice.scope = .host
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        #expect(store.rules.last?.destination?.kind == .ip)
        #expect(store.rules.last?.destination?.value == "203.0.113.7")
    }

    @Test("a failed answer keeps the prompt and saves nothing")
    func failedAnswerKeepsThePromptAndSavesNothing() async {
        let (c, source, store, _) = await make([sampleRequest()])
        await source.setFail(true)
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        #expect(c.queue.pending.count == 1)
        #expect(store.rules.isEmpty)
        #expect(c.status.contains("did not confirm"))
    }

    @Test("a locked store still sends the verdict and reports the unsaved rule")
    func lockedStoreStillSendsTheVerdictAndReports() async {
        let clock = ManualClock()
        let store = makeStore(clock)
        store.settings.security.allowRuleEditing = false
        let (c, source, _, _) = await make([sampleRequest()], store: store)
        c.queue.choice.lifetime = .forever
        await c.submit(.deny)
        let n = await source.answers.count
        #expect(n == 1)
        #expect(store.rules.isEmpty)
        #expect(c.status.contains("rule was not saved"))
    }

    @Test("the queue keeps its order and each alert starts from the defaults")
    func queueKeepsItsOrderAndEachAlertStartsFromTheDefaults() async {
        let a = sampleRequest(host: "a.example.com")
        let b = sampleRequest(host: "b.example.com")
        let (c, _, store, _) = await make([a, b])
        store.settings.alert.defaultLifetime = .forever
        #expect(c.queue.current?.id == a.id)
        #expect(c.queue.queuedBehind == 1)
        c.queue.choice.lifetime = .once
        await c.submit(.allow)
        #expect(c.queue.current?.id == b.id)
        #expect(c.queue.choice.lifetime == .forever, "the next alert starts from the configured defaults, not the last choice")
    }

    @Test("a timeout answers Deny and saves an Until Quit rule")
    func timeoutDeniesAndSavesAnUntilQuitRule() async {
        let (c, source, store, _) = await make([sampleRequest()], store: nil)
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 3
        store.settings.alert.timeoutAction = .deny
        c.dismissCurrent()
        c.enqueue(sampleRequest())
        #expect(c.countdown.remainingSeconds == 3)
        await c.tick()
        await c.tick()
        #expect(c.countdown.remainingSeconds == 1)
        #expect(c.queue.pending.count == 1)
        await c.tick()
        #expect(c.autoDecisions.count == 1)
        #expect(c.autoDecisions.first?.action == .deny)
        #expect(c.queue.pending.isEmpty)
        let denied = await source.answers.map(\.1)
        #expect(denied == [.deny])
        #expect(store.rules.shownCount == 1, "an automatic answer saves an Until Quit rule, like the timer's origin")
        #expect(store.rules.first?.lifetime?.kind == .untilProcessExit)
        #expect(store.rules.first?.action == .deny)
    }

    @Test("a cancelled countdown stops and the cancel timeout dismisses the alert")
    func cancelTimeoutAndCancelledCountdownLeaveNoAnswer() async {
        let (c, _, store, _) = await make([sampleRequest()])
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutAction = .cancel
        store.settings.alert.timeoutSeconds = 2
        c.dismissCurrent()
        c.enqueue(sampleRequest())
        c.countdown.cancel()
        #expect(c.countdown.remainingSeconds == nil)
        await c.tick()
        #expect(c.queue.pending.count == 1)
        c.dismissCurrent()
        c.enqueue(sampleRequest())
        await c.tick()
        await c.tick()
        #expect(c.queue.pending.isEmpty)
    }
}
