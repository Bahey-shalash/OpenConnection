import AgentClient
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Questions nobody answered in time. macOS gives a waiting connection up after 29 seconds, some after 7. The question used to vanish with it.
extension AlertCoordinatorTests {
    private struct Rig {
        let alerts: AlertCoordinator
        let source: FakeSource
        let store: RuleStore
    }
    private func question(_ host: String = "mail.example.com", at date: Date = .distantPast) -> AlertRequest {
        let flow = Flow(
            id: UUID().uuidString, process: ProcessIdentity(path: "/Applications/Mail.app/Contents/MacOS/Mail", instanceID: "one"), userID: 501,
            direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.7", remotePort: 443, verifiedHostnames: [host], timestamp: date)
        return AlertRequest(
            prompt: Prompt(token: UUID(), flow: flow, principal: AgentPrincipal(userID: 501, sessionID: "s"), ruleID: nil, hideFromMonitor: false))
    }
    /// The app with a service that asks about everything no rule covers.
    private func rig(_ requests: [AlertRequest]) async throws -> Rig {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        store.mode = .interactive
        let source = FakeSource(requests)
        let alerts = AlertCoordinator()
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        alerts.context.stillAsked = { store.stillAsked($0, after: $1) }
        alerts.context.settled = { store.settled($0, by: $1) }
        await alerts.refresh()
        return Rig(alerts: alerts, source: source, store: store)
    }

    @Test("a question macOS gave up on stays, and its answer is a rule for the next try")
    func lateQuestionStaysAndItsAnswerIsARule() async throws {
        let r = try await rig([question()])
        r.alerts.queue.choice.lifetime = .once
        await r.source.setRequests([])
        await r.alerts.refresh()
        let late = try #require(r.alerts.queue.current)
        #expect(late.isLate)
        #expect(r.alerts.queue.choice.lifetime == .duration(7200), "there is no connection left to answer once")
        #expect(AlertRuleBuilder.lifetimes(for: late).contains(r.alerts.queue.choice.lifetime), "the menu was empty with a time it does not have")
        #expect(!AlertRuleBuilder.lifetimes(for: late).contains { $0 == .once || $0 == .untilQuit })
        #expect(AlertPresentation.warnings(for: late).isEmpty, "what stands above the buttons moves them when it comes")
        #expect(AlertPresentation.lateNotice(for: late)?.hasPrefix("macOS could not wait longer") == true)
        #expect(r.alerts.sentence(for: late).contains("macOS could not wait longer"), "and it is said")
        await r.alerts.submit(.allow)
        #expect(await r.source.answers.isEmpty, "nobody waits for it at the service")
        #expect(r.store.rules.first?.destination == Destination(.host, "mail.example.com"))
        #expect(r.store.rules.first?.action == .allow)
        #expect(r.alerts.queue.pending.isEmpty)
    }

    @Test("a late question goes when a rule answers it, when nothing is asked any more, and when it is closed")
    func lateQuestionGoesWhenItIsSettled() async throws {
        let r = try await rig([question("a.example.com"), question("b.example.com"), question("c.example.com")])
        await r.source.setRequests([])
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.count == 3)
        try r.store.add(domainRule(.deny, "a.example.com", id: "a"))
        r.alerts.rulesChanged()
        #expect(r.alerts.queue.pending.map(\.displayHost) == ["b.example.com", "c.example.com"])
        r.alerts.dismissCurrent()
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.map(\.displayHost) == ["c.example.com"])
        r.store.settings.general.blockAllTraffic = true
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.isEmpty)
    }

    @Test("the next try takes the place of the late question, with what was picked for it")
    func nextTryTakesThePlaceOfTheLateQuestion() async throws {
        let r = try await rig([question("a.example.com"), question("b.example.com")])
        await r.source.setRequests([])
        await r.alerts.refresh()
        r.alerts.queue.choice.lifetime = .forever
        let again = question("a.example.com")
        await r.source.setRequests([again])
        #expect(r.alerts.queue.merge([again]).isEmpty, "a retry is no news, so it posts no notification")
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.map(\.displayHost) == ["a.example.com", "b.example.com"])
        #expect(r.alerts.queue.current?.id == again.id)
        #expect(r.alerts.queue.current?.isLate == false)
        #expect(r.alerts.queue.choice.lifetime == .forever)
        await r.alerts.submit(.deny)
        #expect(await r.source.answers.map(\.0) == [again.id], "somebody waits again")
    }

    @Test("a question macOS gave up on goes when the same one is already waiting, and that one takes its place")
    func sameQuestionIsNotAskedTwice() async throws {
        let first = question("a.example.com")
        let r = try await rig([first, question("b.example.com")])
        r.alerts.queue.choice.lifetime = .forever
        let same = question("a.example.com")
        let b = r.alerts.queue.pending[1]
        await r.source.setRequests([first, b, same])
        await r.alerts.refresh()
        await r.source.setRequests([b, same])
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.map(\.id) == [same.id, b.id])
        #expect(r.alerts.queue.choice.lifetime == .forever)
        await r.source.setRequests([])
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.map(\.displayHost) == ["a.example.com", "b.example.com"])
    }

    @Test("an answer that comes a moment too late is asked for again instead of being lost")
    func answerAMomentTooLateIsAskedForAgain() async throws {
        let r = try await rig([question()])
        r.alerts.context.source = GoneSource()
        await r.alerts.submit(.allow)
        #expect(r.alerts.queue.current?.isLate == true)
        #expect(r.alerts.problem != nil)
        #expect(r.store.rules.isEmpty)
        await r.alerts.submit(.allow)
        #expect(r.store.rules.count == 1)
    }

    @Test("at most twenty late questions are kept, the one in front and the newest")
    func atMostTwentyLateQuestionsAreKept() async throws {
        let r = try await rig((1...23).map { question("site\($0).example.com") })
        await r.source.setRequests([])
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.count == AlertQueue.lateLimit)
        #expect(r.alerts.queue.pending.prefix(2).map(\.displayHost) == ["site1.example.com", "site5.example.com"])
    }

    @Test("a dismissed question does not come back while the service still waits")
    func dismissedQuestionDoesNotComeBack() async {
        let first = sampleRequest()
        let c = AlertCoordinator()
        let source = FakeSource([first, sampleRequest()])
        c.context.source = source
        await c.refresh()
        c.dismissCurrent()
        await c.refresh()
        #expect(!c.queue.pending.contains { $0.id == first.id })
        #expect(c.queue.pending.count == 1)
    }

    /// In the test Mac the card said "this connection was blocked" for a moment after Allow, although the page had loaded.
    @Test("a question whose answer is on its way does not turn late", arguments: [true, false])
    func answeredQuestionDoesNotTurnLate(accepted: Bool) async throws {
        let r = try await rig([question()])
        let alerts = r.alerts
        var lateMeanwhile: Bool?
        alerts.context.source = SlowSource(accepts: accepted) {
            await alerts.refresh()
            lateMeanwhile = alerts.queue.current?.isLate
        }
        await alerts.submit(.allow)
        #expect(lateMeanwhile == false)
        #expect(alerts.queue.current?.isLate == (accepted ? nil : true), "an answer that did not count leaves a question for the next try")
        #expect(alerts.queue.answering == nil)
    }

    @Test("a question the service still asks comes back although the clock was set back")
    func aSettledQuestionComesBackAfterTheClockWasSetBack() async throws {
        let clock = ManualClock()
        let r = try await rig([question(), question()])
        r.alerts.context.clock = clock
        let (first, second) = (r.alerts.queue.pending[0], r.alerts.queue.pending[1])
        r.alerts.context.settled = { flows, _ in Set(flows.map(\.id)) }
        r.alerts.queue.answerSaved(Rule(id: "r", action: .deny), to: first)
        await r.source.setRequests([second])
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.isEmpty, "the answer settled it")
        clock.setWallClock(to: clock.now().addingTimeInterval(-3_600))
        clock.advance(by: AlertQueue.catchUp)
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.map(\.id) == [second.id])
    }
}

/// A service that drops the question before its reply arrives, and the app looks in between.
private struct SlowSource: PromptSource {
    let accepts: Bool
    let meanwhile: @MainActor () async -> Void
    func fetchRequests() async throws -> [AlertRequest] { [] }
    func respond(to request: AlertRequest, action: Action) async throws {
        await meanwhile()
        if !accepts { throw AgentClientError.service(.unavailable) }
    }
}

/// A service whose question ended before the answer arrived.
private struct GoneSource: PromptSource {
    func fetchRequests() async throws -> [AlertRequest] { [] }
    func respond(to request: AlertRequest, action: Action) async throws { throw AgentClientError.service(.stalePrompt) }
}
