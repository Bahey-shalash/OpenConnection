import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// A Focus on its way from macOS to the service, and the questions on their way back.
@MainActor struct FocusFollowerTests {
    private let notifier = RecordingNotifier()
    private let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
    private let model: AppGraph
    private let backend = FakeBackend()
    private let work = Profile(id: "work", name: "Work", mode: .silentDeny)

    init() { model = AppGraph.testing(notifier: notifier, clock: clock) }

    private func connect() async {
        await backend.setPush(false)
        await model.store.attach(backend)
        await model.focus.attached()
    }
    private func held(_ host: String, path: String = "/Applications/Mail.app/Contents/MacOS/Mail") -> Prompt {
        let flow = Flow(
            id: UUID().uuidString, process: ProcessIdentity(path: path, instanceID: "one"), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.7", remotePort: 443, verifiedHostnames: [host], timestamp: clock.now())
        return Prompt(token: UUID(), flow: flow, principal: AgentPrincipal(userID: 501, sessionID: "s"), ruleID: nil, hideFromMonitor: false)
    }

    @Test("a change goes to the service with its time, and Settings shows it")
    func aChange() async {
        await connect()
        #expect(await backend.focusCalls.isEmpty, "nothing is asked of macOS or the service without a Focus")
        await model.focus.changed(to: FocusChoice(profileID: "work", holdsQuestions: true))
        #expect(await backend.focusCalls.map(\.at) == [1_800_000_000])
        #expect(model.store.mirror.status.focus?.choice == FocusChoice(profileID: "work", holdsQuestions: true))
    }

    @Test("a change that comes before the service is delivered when it connects, the last one only")
    func beforeTheService() async {
        let first = Task { await model.focus.changed(to: FocusChoice(profileID: "work")) }
        await until("the first waits") { clock.sleeperCount == 1 }
        clock.advance(by: 1)
        let second = Task { await model.focus.changed(to: FocusChoice()) }
        await until("the second waits") { clock.sleeperCount == 2 }
        await connect()
        await first.value
        await second.value
        #expect(await backend.focus == FocusStatus(choice: FocusChoice(), changedAt: 1_800_000_001))
        #expect(await backend.focusCalls.allSatisfy { $0.choice.isEmpty })
    }

    @Test("without a service macOS gets its answer after a while, and the change is kept")
    func noService() async {
        let change = Task { await model.focus.changed(to: FocusChoice(holdsQuestions: true)) }
        await until("it waits") { clock.sleeperCount == 1 }
        clock.advance(by: 10)
        await change.value
        #expect(await backend.focusCalls.isEmpty)
        await connect()
        #expect(await backend.focus.choice.holdsQuestions)
    }

    @Test("a start of the app checks a Focus the service remembers, and only then")
    func atStart() async {
        var asked = 0
        model.focus.current = {
            asked += 1
            return FocusChoice()
        }
        await connect()
        #expect(asked == 0, "nobody used a Focus here")
        await backend.holdFocus(FocusStatus(choice: FocusChoice(profileID: "work"), changedAt: 1))
        await model.focus.attached()
        #expect(asked == 1)
        #expect(await backend.focus.choice == FocusChoice(), "it ended while nothing could tell the service")
        model.focus.current = { nil }
        await backend.holdFocus(FocusStatus(choice: FocusChoice(profileID: "work"), changedAt: 1))
        await model.focus.attached()
        #expect(await backend.focus.choice.profileID == "work", "macOS does not say, so what is known stays")
    }

    @Test("held questions join the others once the Focus ended, with one notification, and their answer is a rule for the next try")
    func heldQuestions() async throws {
        await connect()
        model.store.mode = .interactive
        await model.store.flushRemote()
        await model.focus.changed(to: FocusChoice(holdsQuestions: true))
        await backend.holdFocus(
            FocusStatus(choice: FocusChoice(holdsQuestions: true), changedAt: 1_800_000_000),
            questions: [held("one.example.com"), held("one.example.com"), held("two.example.com")])
        #expect(model.alerts.queue.pending.isEmpty)
        clock.advance(by: 60)
        await model.focus.changed(to: FocusChoice())
        #expect(model.alerts.queue.pending.map(\.displayHost) == ["one.example.com", "two.example.com"])
        #expect(model.alerts.queue.pending.allSatisfy { $0.isLate })
        #expect(notifier.posted.filter { $0.kind == .connectionAlert }.count == 1)
        #expect(model.store.rules.isEmpty)
        let front = try #require(model.alerts.queue.current)
        #expect(!AlertRuleBuilder.lifetimes(for: front).contains(.once), "there is no connection left to allow once")
        #expect(AlertPresentation.warnings(for: front).first?.hasPrefix("Your Focus was on") == true, "the card names the reason")
        // A second end of the Focus brings nothing twice.
        clock.advance(by: 1)
        await model.focus.changed(to: FocusChoice())
        #expect(model.alerts.queue.pending.count == 2)
    }

    @Test("a held question that a rule answers, or that is asked already, is not shown")
    func settledQuestions() async throws {
        await connect()
        model.store.mode = .interactive
        var rule = Rule(id: "block", action: .deny, destination: Destination(.host, "one.example.com"))
        rule.direction = .outgoing
        try model.store.repository.add(rule)
        await model.store.flushRemote()
        model.alerts.enqueue(AlertRequest(prompt: held("two.example.com")))
        await backend.holdFocus(
            FocusStatus(changedAt: 1), questions: [held("one.example.com"), held("two.example.com"), held("three.example.com")])
        await model.focus.attached()
        #expect(model.alerts.queue.pending.map(\.displayHost) == ["two.example.com", "three.example.com"])
        #expect(model.alerts.queue.pending.map(\.isLate) == [false, true])
    }

    @Test("a choice by hand can be taken back")
    func release() async {
        await connect()
        await model.store.mirror.releaseProfileChoice()
        #expect(await backend.releases == 1)
        #expect(model.store.activeProfileID == nil)
    }

    @Test("what the Focus asks for is told in words")
    func words() {
        let name: (String) -> String? = { $0 == "work" ? "Work" : nil }
        #expect(SettingsText.focusLine(FocusChoice(profileID: "work", holdsQuestions: true), profileName: name) == "Profile “Work” · Questions wait")
        #expect(SettingsText.focusLine(FocusChoice(holdsQuestions: true), profileName: name) == "Questions wait")
        #expect(SettingsText.focusLine(FocusChoice(), profileName: name) == nil)
    }
}
