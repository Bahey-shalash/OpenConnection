import AgentClient
import PortsTestSupport
import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing

/// The alert's countdown and default answer, and the one-second guard on keyboard answers.
extension AlertCoordinatorTests {
    private struct Rig {
        let alerts: AlertCoordinator
        let source: FakeSource
        let store: RuleStore
        let clock: ManualClock
        let notifier: RecordingNotifier
    }

    private func rig(_ requests: [AlertRequest] = [], configure: (RuleStore) -> Void = { _ in }) async -> Rig {
        let clock = ManualClock()
        let store = makeStore(clock)
        configure(store)
        let source = FakeSource(requests)
        let alerts = AlertCoordinator()
        let notifier = RecordingNotifier()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.clock = clock
        alerts.context.settings = { store.settings.alert }
        alerts.context.notifier = notifier
        await alerts.refresh()
        return Rig(alerts: alerts, source: source, store: store, clock: clock, notifier: notifier)
    }

    /// Pins invariants.md F33: automatic answers are off by default, with 20 seconds and the answer Deny, and then no countdown runs.
    @Test("the countdown is off by default, with twenty seconds and the answer Deny")
    func countdownIsOffByDefaultWithTwentySecondsAndDeny() async {
        let alert = AppSettings.Alert()
        #expect(!alert.timeoutEnabled)
        #expect(alert.timeoutSeconds == 20)
        #expect(alert.timeoutAction == .deny)
        let r = await rig([sampleRequest()])
        #expect(r.alerts.countdown.remainingSeconds == nil, "no countdown for an ordinary prompt")
        await r.alerts.tick()
        #expect(r.alerts.queue.pending.count == 1)
    }

    /// Pins invariants.md F33: a prompt with a code-signature issue is always counted down, and always answered Deny.
    @Test("a signature issue is always counted down and answered Deny")
    func signatureIssueIsAlwaysCountedDownAndDenied() async {
        let issue = SignatureIssue(kind: .modified, detail: "changed")
        let request = AlertRequest(
            flowID: "f", processPath: "/tmp/p", processCodeID: "com.example.p", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i",
            signatureIssue: issue)
        let r = await rig([request]) { $0.settings.alert.timeoutAction = .allow }
        #expect(r.alerts.countdown.remainingSeconds == 20)
        for _ in 0..<20 { await r.alerts.tick() }
        let answers = await r.source.answers.map(\.1)
        #expect(answers == [.deny], "the setting says allow, the identity problem says deny")
    }

    @Test("switched off while it counts, the countdown ends and the question stays, but not for a failed identity check", arguments: [true, false])
    func countdownEndsWithTheSetting(hasIssue: Bool) async {
        let request = AlertRequest(
            flowID: "f", processPath: "/tmp/p", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i",
            signatureIssue: hasIssue ? SignatureIssue(kind: .modified, detail: "changed") : nil)
        let r = await rig([request]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 5
            $0.settings.alert.timeoutAction = .allow
        }
        await r.alerts.tick()
        #expect(r.alerts.countdown.remainingSeconds == 4)
        r.store.settings.alert.timeoutEnabled = false
        for _ in 0..<5 { await r.alerts.tick() }
        #expect(!r.alerts.countdown.isCounting)
        #expect(await r.source.answers.map(\.1) == (hasIssue ? [.deny] : []))
        #expect(r.alerts.queue.pending.count == (hasIssue ? 0 : 1))
    }

    /// Pins invariants.md F33: at zero the default answer is sent with an Until Quit rule marked with the timeout text, stored unapproved,
    /// and a notification is posted.
    @Test("at zero the default answer makes an unapproved, marked Until Quit rule and notifies")
    func atZeroTheDefaultAnswerMakesAnUnapprovedMarkedUntilQuitRuleAndNotifies() async throws {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 2
            $0.settings.alert.timeoutAction = .deny
        }
        #expect(r.alerts.countdown.remainingSeconds == 2)
        await r.alerts.tick()
        await r.alerts.tick()
        let rule = try #require(r.store.rules.first)
        #expect(rule.action == .deny)
        #expect(rule.lifetime?.kind == .untilProcessExit)
        #expect(rule.notes?.contains(RuleRepository.alertTimeoutMarker) == true)
        #expect(!r.store.metadata(for: rule.id).approved, "stored unapproved")
        #expect(r.notifier.posted.map(\.kind).filter { $0 == .alertTimeout }.count == 1)
        #expect(r.alerts.autoDecisions.map(\.action) == [.deny])
    }

    /// The filter ends an unanswered question after 29 seconds (TCP) or 7 (anything else), F13. An answer that comes later reaches nobody.
    @Test(
        "the automatic answer comes before the filter gives the connection up",
        arguments: [(300, Transport.tcp, 0.0, 25), (300, .udp, 0, 5), (10, .tcp, 0, 10), (3, .udp, 0, 3), (20, .tcp, 12, 13), (20, .tcp, 60, 1)])
    func automaticAnswerComesBeforeTheFilterGivesUp(asked: Int, transport: Transport, waited: Double, counts: Int) {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let request = AlertRequest(
            flowID: "f", processPath: "/tmp/p", remoteAddress: "203.0.113.9", remotePort: 443, transport: transport, createdAt: now.addingTimeInterval(-waited))
        var settings = AppSettings.Alert()
        settings.timeoutEnabled = true
        settings.timeoutSeconds = asked
        let countdown = AlertCountdown()
        countdown.restart(for: request, settings: settings, now: now)
        #expect(countdown.remainingSeconds == counts)
        #expect(countdown.totalSeconds == counts)
    }

    /// Pins invariants.md F33: when the process cannot be waited for the automatic answer is Once, which saves no rule.
    @Test("without an Until Quit token the automatic answer is Once and saves no rule")
    func withoutUntilQuitTheAutomaticAnswerIsOnceAndSavesNoRule() async {
        let r = await rig([sampleRequest(instance: nil)]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 1
            $0.settings.alert.timeoutAction = .allow
        }
        await r.alerts.tick()
        let answers = await r.source.answers.map(\.1)
        #expect(answers == [.allow])
        #expect(r.store.rules.isEmpty)
    }

    /// Pins invariants.md F33: the answer "Cancel" only dismisses the alert locally and tells the service nothing.
    @Test("the answer Cancel only dismisses the alert locally")
    func cancelOnlyDismissesTheAlertLocally() async {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 1
            $0.settings.alert.timeoutAction = .cancel
        }
        await r.alerts.tick()
        #expect(r.alerts.queue.pending.isEmpty)
        let answers = await r.source.answers
        #expect(answers.isEmpty)
        #expect(r.store.rules.isEmpty)
        #expect(!r.notifier.posted.contains { $0.kind == .alertTimeout })
    }

    /// Pins invariants.md F35: a keyboard answer is ignored until a full second after the alert appeared, and works at one second.
    @Test("a keyboard answer is ignored until one second after the alert appears")
    func keyboardAnswerIsIgnoredUntilOneSecondAfterTheAlertAppears() async {
        let r = await rig([sampleRequest()])
        r.alerts.queue.choice.lifetime = .once
        await r.alerts.keyboardConfirm(.allow, by: .person)
        r.clock.advance(by: 0.9)
        await r.alerts.keyboardConfirm(.allow, by: .person)
        var count = await r.source.answers.count
        #expect(count == 0, "at 0.9 s nothing happens")
        r.clock.advance(by: 0.1)
        await r.alerts.keyboardConfirm(.allow, by: .person)
        count = await r.source.answers.count
        #expect(count == 1, "at 1.0 s the key answers")
    }

    /// Pins invariants.md K16 (BUG-MDL-03): a failed automatic answer should keep the deadline, so a later tick retries or denies.
    @Test("a failed automatic answer keeps the countdown, so a later tick retries")
    func failedAutomaticAnswerKeepsTheCountdownSoALaterTickRetries() async {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 1
            $0.settings.alert.timeoutAction = .deny
        }
        await r.source.setFail(true)
        await r.alerts.tick()
        #expect(r.alerts.queue.pending.count == 1, "the answer failed, the prompt is still waiting")
        await r.source.setFail(false)
        await r.alerts.tick()
        let answered = await r.source.answers.count
        #expect(r.alerts.countdown.remainingSeconds != nil || answered > 0, "after the next tick a deny is sent or the countdown restarts")
        #expect(answered == 1, "the retry went through")
        #expect(r.alerts.queue.pending.isEmpty)
    }

    /// BUG-MDL-03: the deadline stays through several failures, and from the second one the deny is sent without a rule.
    @Test("a repeated failure falls back to a deny without a rule")
    func repeatedFailureFallsBackToADenyWithoutARule() async {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 1
            $0.settings.alert.timeoutAction = .deny
        }
        await r.source.setFail(true)
        for _ in 0..<3 {
            await r.alerts.tick()
            #expect(r.alerts.countdown.remainingSeconds != nil, "the countdown is still running")
            #expect(r.alerts.queue.pending.count == 1)
        }
        await r.source.setFail(false)
        await r.alerts.tick()
        let answers = await r.source.answers.map(\.1)
        #expect(answers == [.deny])
        #expect(r.store.rules.isEmpty, "after failed attempts the verdict is sent without a rule")
        #expect(r.alerts.countdown.remainingSeconds == nil)
    }

    /// The Mac slept, or the service gave the connection up first: nothing was allowed, so nothing may say so.
    @Test("an automatic answer that came too late reports no decision")
    func anAutomaticAnswerThatCameTooLateReportsNoDecision() async {
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutAction = .allow
        let source = RuleStoringSource([sampleRequest()])
        await source.setFailure(AgentClientError.service(.stalePrompt))
        let alerts = AlertCoordinator()
        let notifier = RecordingNotifier()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        alerts.context.notifier = notifier
        await alerts.refresh()
        for _ in 0..<20 { await alerts.tick() }
        #expect(alerts.queue.pending.isEmpty)
        #expect(alerts.autoDecisions.isEmpty)
        #expect(!notifier.posted.contains { $0.kind == .alertTimeout })
    }

    /// A correction after a wake, or by hand: the time a question has stood is not read off the wall clock.
    @Test("a question stays answerable when the clock is set back")
    func aQuestionStaysAnswerableWhenTheClockIsSetBack() async throws {
        let r = await rig([sampleRequest()])
        let request = try #require(r.alerts.queue.current)
        r.clock.setWallClock(to: r.clock.now().addingTimeInterval(-3600))
        await r.alerts.click(.allow, on: request, by: .person)
        #expect(r.alerts.queue.pending.count == 1, "it has not stood long enough yet")
        r.clock.advance(by: 1)
        await r.alerts.settle()
        #expect(!r.alerts.isSettling)
        await r.alerts.click(.allow, on: request, by: .person)
        #expect(r.alerts.queue.pending.isEmpty)
    }

    @Test("the line about an answer stays its whole time, also when the answer before was given a moment ago")
    func theLineAboutAnAnswerStaysItsWholeTime() async {
        let r = await rig([sampleRequest()])
        await r.alerts.submit(.deny)
        let first = Task { await r.alerts.part() }
        await r.clock.waitForSleepers()
        r.clock.advance(by: AlertCoordinator.partingTime - 1)
        r.alerts.context.source = FakeSource([sampleRequest(host: "b.example.org")])
        await r.alerts.refresh()
        await r.alerts.submit(.allow)
        let second = Task { await r.alerts.part() }
        await r.clock.waitForSleepers(2)
        r.clock.advance(by: 1)
        await first.value
        #expect(r.alerts.parting?.place == "b.example.org", "it has shown for one second")
        r.clock.advance(by: AlertCoordinator.partingTime)
        await second.value
        #expect(r.alerts.parting == nil)
    }

    /// Holds the answer until the test lets it go, and can then fail it.
    private actor HeldSource: PromptSource {
        let requests: [AlertRequest]
        private var held: CheckedContinuation<Void, any Error>?
        private var arrived: CheckedContinuation<Void, Never>?
        init(_ requests: [AlertRequest]) { self.requests = requests }
        func fetchRequests() async throws -> [AlertRequest] { requests }
        func respond(to request: AlertRequest, action: Action) async throws {
            try await withCheckedThrowingContinuation {
                held = $0
                arrived?.resume()
                arrived = nil
            }
        }
        func waitForAnswer() async { if held == nil { await withCheckedContinuation { arrived = $0 } } }
        func finish(_ result: Result<Void, any Error>) {
            held?.resume(with: result)
            held = nil
        }
    }

    @Test("the timer that runs out while a person's answer is on its way leaves that answer alone", arguments: [true, false])
    func theTimerLeavesAnAnswerOnItsWayAlone(_ succeeds: Bool) async throws {
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 5
        let source = HeldSource([sampleRequest()])
        let alerts = AlertCoordinator()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        alerts.context.markNewRulesUnapproved = { true }
        await alerts.refresh()
        alerts.queue.choice.lifetime = .forever
        let answer = Task { await alerts.submit(.allow) }
        await source.waitForAnswer()
        for _ in 0..<6 { await alerts.tick() }
        // A key pressed while the answer is under way must not change what was sent.
        #expect(alerts.queue.choice.lifetime == .forever)
        alerts.queue.pick(.untilQuit)
        await source.finish(succeeds ? .success(()) : .failure(StoreError.invalid("unreachable")))
        await answer.value
        if succeeds {
            let rule = try #require(store.rules.first)
            #expect(rule.lifetime == nil)
            #expect(!store.metadata(for: rule.id).approved, "a new Forever rule is marked as new")
        } else {
            #expect(alerts.countdown.failures == 0, "the timer has not tried yet")
            #expect(alerts.countdown.remainingSeconds != nil, "and it still counts")
        }
    }

    @Test("a failed automatic answer leaves what the person chose")
    func aFailedAutomaticAnswerLeavesWhatThePersonChose() async {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 2
        }
        await r.source.setFail(true)
        await r.alerts.tick()
        r.alerts.queue.pick(.forever)
        r.alerts.queue.choice.notes = "for the backup"
        for _ in 0..<3 { await r.alerts.tick() }
        #expect(r.alerts.queue.choice.lifetime == .forever && r.alerts.queue.choice.notes == "for the backup")
    }

    @Test("a note typed while the automatic answer is on its way does not leave the automatic choice behind")
    func typingWhileAnAutomaticAnswerIsOnItsWay() async {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 2
        }
        r.alerts.queue.pick(.forever)
        await r.source.setFail(true)
        await r.source.doWhileAnswering { r.alerts.queue.choice.notes = "for the backup" }
        for _ in 0..<3 { await r.alerts.tick() }
        #expect(r.alerts.problem != nil, "the automatic answer was tried and failed")
        #expect(r.alerts.queue.choice.lifetime == .forever && r.alerts.queue.choice.notes == "for the backup")
    }
}
