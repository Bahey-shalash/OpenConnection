import PortsTestSupport
import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// The alert's countdown and default answer, and the one-second guard on keyboard answers.
@MainActor final class AlertCountdownTests: XCTestCase {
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

    /// Pins invariants.md F33: automatic answers are off by default, with 30 seconds and the answer Deny, and then no countdown runs.
    func testTheCountdownIsOffByDefaultWithThirtySecondsAndDeny() async {
        let alert = AppSettings.Alert()
        XCTAssertFalse(alert.timeoutEnabled)
        XCTAssertEqual(alert.timeoutSeconds, 30)
        XCTAssertEqual(alert.timeoutAction, .deny)
        let r = await rig([sampleRequest()])
        XCTAssertNil(r.alerts.countdown.remainingSeconds, "no countdown for an ordinary prompt")
        await r.alerts.tick()
        XCTAssertEqual(r.alerts.queue.pending.count, 1)
    }

    /// Pins invariants.md F33: a prompt with a code-signature issue is always counted down, and always answered Deny.
    func testASignatureIssueIsAlwaysCountedDownAndDenied() async {
        let issue = SignatureIssue(kind: .modified, detail: "changed")
        let request = AlertRequest(
            flowID: "f", processPath: "/tmp/p", processCodeID: "com.example.p", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i",
            signatureIssue: issue)
        let r = await rig([request]) { $0.settings.alert.timeoutAction = .allow }
        XCTAssertEqual(r.alerts.countdown.remainingSeconds, 30)
        for _ in 0..<30 { await r.alerts.tick() }
        let answers = await r.source.answers.map(\.1)
        XCTAssertEqual(answers, [.deny], "the setting says allow, the identity problem says deny")
    }

    /// Pins invariants.md F33: at zero the default answer is sent with an Until Quit rule marked with the timeout text, stored unapproved,
    /// and a notification is posted.
    func testAtZeroTheDefaultAnswerMakesAnUnapprovedMarkedUntilQuitRuleAndNotifies() async throws {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 2
            $0.settings.alert.timeoutAction = .deny
        }
        XCTAssertEqual(r.alerts.countdown.remainingSeconds, 2)
        await r.alerts.tick()
        await r.alerts.tick()
        let rule = try XCTUnwrap(r.store.rules.first)
        XCTAssertEqual(rule.action, .deny)
        XCTAssertEqual(rule.lifetime?.kind, .untilProcessExit)
        XCTAssertTrue(rule.notes?.contains(RuleRepository.alertTimeoutMarker) == true)
        XCTAssertFalse(r.store.metadata(for: rule.id).approved, "stored unapproved")
        XCTAssertEqual(r.notifier.posted.map(\.kind).filter { $0 == .alertTimeout }.count, 1)
        XCTAssertEqual(r.alerts.autoDecisions.map(\.action), [.deny])
    }

    /// Pins invariants.md F33: when the process cannot be waited for the automatic answer is Once, which saves no rule.
    func testWithoutUntilQuitTheAutomaticAnswerIsOnceAndSavesNoRule() async {
        let r = await rig([sampleRequest(instance: nil)]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 1
            $0.settings.alert.timeoutAction = .allow
        }
        await r.alerts.tick()
        let answers = await r.source.answers.map(\.1)
        XCTAssertEqual(answers, [.allow])
        XCTAssertTrue(r.store.rules.isEmpty)
    }

    /// Pins invariants.md F33: the answer "Cancel" only dismisses the alert locally and tells the service nothing.
    func testCancelOnlyDismissesTheAlertLocally() async {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 1
            $0.settings.alert.timeoutAction = .cancel
        }
        await r.alerts.tick()
        XCTAssertTrue(r.alerts.queue.pending.isEmpty)
        let answers = await r.source.answers
        XCTAssertTrue(answers.isEmpty)
        XCTAssertTrue(r.store.rules.isEmpty)
        XCTAssertFalse(r.notifier.posted.contains { $0.kind == .alertTimeout })
    }

    /// Pins invariants.md F35: a keyboard answer is ignored until a full second after the alert appeared, and works at one second.
    func testAKeyboardAnswerIsIgnoredUntilOneSecondAfterTheAlertAppears() async {
        let r = await rig([sampleRequest()])
        r.alerts.queue.choice.lifetime = .once
        await r.alerts.keyboardConfirm(.allow)
        r.clock.advance(by: 0.9)
        await r.alerts.keyboardConfirm(.allow)
        var count = await r.source.answers.count
        XCTAssertEqual(count, 0, "at 0.9 s nothing happens")
        r.clock.advance(by: 0.1)
        await r.alerts.keyboardConfirm(.allow)
        count = await r.source.answers.count
        XCTAssertEqual(count, 1, "at 1.0 s the key answers")
    }

    /// Pins invariants.md K16 (BUG-MDL-03): a failed automatic answer should keep the deadline, so a later tick retries or denies.
    func testAFailedAutomaticAnswerShouldNotLeaveTheAlertWithoutACountdown() async {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 1
            $0.settings.alert.timeoutAction = .deny
        }
        await r.source.setFail(true)
        await r.alerts.tick()
        XCTAssertEqual(r.alerts.queue.pending.count, 1, "the answer failed, the prompt is still waiting")
        await r.source.setFail(false)
        await r.alerts.tick()
        let answered = await r.source.answers.count
        XCTAssertTrue(r.alerts.countdown.remainingSeconds != nil || answered > 0, "after the next tick a deny is sent or the countdown restarts")
        XCTAssertEqual(answered, 1, "the retry went through")
        XCTAssertTrue(r.alerts.queue.pending.isEmpty)
    }

    /// BUG-MDL-03: the deadline stays through several failures, and from the second one the deny is sent without a rule.
    func testARepeatedFailureFallsBackToADenyWithoutARule() async {
        let r = await rig([sampleRequest()]) {
            $0.settings.alert.timeoutEnabled = true
            $0.settings.alert.timeoutSeconds = 1
            $0.settings.alert.timeoutAction = .deny
        }
        await r.source.setFail(true)
        for _ in 0..<3 {
            await r.alerts.tick()
            XCTAssertNotNil(r.alerts.countdown.remainingSeconds, "the countdown is still running")
            XCTAssertEqual(r.alerts.queue.pending.count, 1)
        }
        await r.source.setFail(false)
        await r.alerts.tick()
        let answers = await r.source.answers.map(\.1)
        XCTAssertEqual(answers, [.deny])
        XCTAssertTrue(r.store.rules.isEmpty, "after failed attempts the verdict is sent without a rule")
        XCTAssertNil(r.alerts.countdown.remainingSeconds)
    }
}
