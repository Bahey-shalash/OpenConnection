import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// After an answer: what is said about it, how it is changed or taken back, and what the next question starts with.
@MainActor struct AnswerReceiptTests {
    private let clock = ManualClock()
    private let graph: AppGraph
    private var alerts: AlertCoordinator { graph.alerts }
    private var repository: RuleRepository { graph.store.repository }

    init() { graph = AppGraph.testing(clock: clock) }

    private func ask(_ requests: [AlertRequest]) async {
        alerts.context.source = FakeSource(requests)
        await alerts.refresh()
    }

    @Test("an answer is said beside the next question, and can be turned around, forgotten, and taken back")
    func answerIsSaidAndCanBeChanged() async throws {
        await ask([sampleRequest(), sampleRequest(host: "b.example.org")])
        alerts.queue.pick(.forever)
        await alerts.submit(.allow)
        let receipt = try #require(alerts.receipt)
        #expect(receipt.place == "files.example.org")
        #expect(receipt.action(in: repository) == .allow)
        #expect(graph.history.undoName != nil, "Command-Z takes an answer back")
        try receipt.reverse(in: repository, history: graph.history)
        #expect(receipt.action(in: repository) == .deny)
        #expect(repository.policy.rules.map(\.action) == [.deny, .deny] && repository.policy.rules.shownCount == 1)
        graph.history.undo()
        #expect(receipt.action(in: repository) == .allow)
        try receipt.forget(in: repository, history: graph.history)
        #expect(repository.policy.rules.isEmpty)
        #expect(receipt.rule(in: repository) == nil)
        graph.history.undo()
        #expect(repository.policy.rules.count == 1)
    }

    @Test("a forgotten answer is said to come back as a question only where questions are asked", arguments: OperationMode.allCases)
    func whatFollowsAForgottenAnswer(mode: OperationMode) async throws {
        // A question about a changed signature comes in every mode.
        await ask([sampleRequest(), sampleRequest(host: "b.example.org")])
        alerts.queue.pick(.forever)
        await alerts.submit(.allow)
        let receipt = try #require(alerts.receipt)
        repository.mode = mode
        try receipt.forget(in: repository, history: graph.history)
        let said = try #require(graph.history.said?.text)
        #expect(said.hasPrefix("Answer forgotten."))
        #expect(said.contains("You are asked again") == (mode == .interactive), "\(said)")
    }

    @Test(
        "an answer for any server holds for an app that is set to ask, however its signature names it", arguments: [Action.allow, .deny],
        [nil, "ABCDE12345"] as [String?])
    func answerHoldsAgainstTheRuleThatAsks(action: Action, team: String?) async throws {
        let tool = AppSubject(path: "/opt/tool", codeIdentifier: "tool", teamIdentifier: team)
        try repository.setAccess(.ask, for: tool, pathOnly: false)
        let asking = try #require(repository.rules.individual.first)
        // Since the app was set to ask, new rules know apps by their location only.
        repository.settings.alert.preferPathBasedRules = team != nil
        await ask([
            AlertRequest(
                flowID: "f", processPath: tool.path, processCodeID: tool.codeIdentifier, processTeam: team, remoteAddress: "203.0.113.7", remotePort: 443,
                verifiedHostnames: ["a.example.org"], userID: getuid(), askRuleID: asking.id)
        ])
        alerts.queue.pick(.forever)
        alerts.queue.choice.scope = .anyServer
        await alerts.submit(action)
        #expect(repository.rule(asking.id) != nil, "the choice for the app stays")
        func answer(_ process: ProcessIdentity) throws -> Action {
            var engine = try PolicyEngine(policy: repository.policy)
            return engine.evaluate(
                Flow(
                    id: "next", process: process, userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                    verifiedHostnames: ["b.example.org"], timestamp: repository.now)
            ).action
        }
        #expect(try answer(tool.process) == action)
        #expect(try answer(ProcessIdentity(path: "/opt/other")) == .ask, "another app still asks")
    }

    @Test("an answer that counted once has nothing to change")
    func answerForOnceHasNothingToChange() async throws {
        await ask([sampleRequest()])
        alerts.queue.pick(.once)
        await alerts.submit(.deny)
        let receipt = try #require(alerts.receipt)
        #expect(receipt.rule(in: repository) == nil)
        #expect(receipt.action(in: repository) == .deny)
        #expect(!receipt.canReverse(in: repository))
        #expect(alerts.spokenAnswer.text == "Blocked curl, files.example.org", "VoiceOver says it, also when the countdown answered")
    }

    @Test("blocking a whole app is not turned into its opposite by one click")
    func blockingTheWholeAppIsNotReversed() async throws {
        await ask([sampleRequest()])
        await alerts.denyAnyConnection()
        let receipt = try #require(alerts.receipt)
        #expect(receipt.rule(in: repository) != nil)
        #expect(!receipt.canReverse(in: repository))
    }

    @Test("an app that is blocked in a question stays blocked when it is updated in place", arguments: [true, false])
    func aBlockedAppStaysBlocked(isWhole: Bool) async throws {
        repository.mode = .silentAllow
        let request = sampleRequest()
        await ask([request])
        alerts.queue.pick(.forever)
        if isWhole { await alerts.denyAnyConnection() } else { await alerts.submit(.deny) }
        func answer(_ process: ProcessIdentity) throws -> Action {
            var engine = try PolicyEngine(policy: repository.policy)
            return engine.evaluate(
                Flow(
                    id: "next", process: process, userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: request.remoteAddress,
                    remotePort: request.remotePort, verifiedHostnames: request.verifiedHostnames, timestamp: repository.now)
            ).action
        }
        #expect(try answer(ProcessIdentity(path: request.processPath)) == .deny)
        let signed = ProcessIdentity(
            path: "/opt/moved/curl", codeIdentifier: request.processCodeID, teamIdentifier: request.processTeam, signatureTrusted: true)
        #expect(try answer(signed) == .deny)
        #expect(try answer(ProcessIdentity(path: "/opt/other")) == .allow)
        #expect(repository.rules.shownCount == 1)
    }

    @Test("what was answered is forgotten when questions start again")
    func receiptGoesWhenQuestionsStartAgain() async {
        await ask([sampleRequest()])
        await alerts.submit(.deny)
        await alerts.refresh()
        #expect(alerts.receipt != nil, "it stays while nothing new comes")
        alerts.enqueue(sampleRequest(host: "later.example.org"))
        #expect(alerts.receipt == nil)
    }

    @Test("the picked duration starts the next question of the same app, for ten minutes, but Forever is picked each time anew")
    func pickedDurationStaysForTheNextQuestion() async {
        await ask([sampleRequest(), sampleRequest(host: "b.example.org"), sampleRequest(host: "c.example.org")])
        let usual = alerts.queue.choice.lifetime
        let other = LifetimeOption.duration(LifetimeDuration.oneMinute)
        #expect(usual != other)
        alerts.queue.pick(other)
        await alerts.submit(.deny)
        #expect(alerts.queue.choice.lifetime == other)
        alerts.queue.pick(.forever)
        await alerts.submit(.deny)
        #expect(alerts.queue.choice.lifetime == usual)
    }

    @Test("the picked duration does not reach another app")
    func pickedDurationIsForOneApp() async {
        let stranger = AlertRequest(
            flowID: UUID().uuidString, processPath: "/usr/bin/ssh", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: ["b.example.org"])
        await ask([sampleRequest(), stranger])
        alerts.queue.pick(.duration(LifetimeDuration.oneMinute))
        await alerts.submit(.deny)
        #expect(alerts.queue.current?.processPath == "/usr/bin/ssh")
        #expect(alerts.queue.choice.lifetime != .duration(LifetimeDuration.oneMinute))
    }

    @Test("the last answer stays in its window for a moment, and longer under the pointer")
    func lastAnswerStaysForAMoment() async {
        await ask([sampleRequest(), sampleRequest(host: "b.example.org")])
        await alerts.submit(.deny)
        #expect(alerts.parting == nil, "another question shows")
        await alerts.submit(.deny)
        #expect(alerts.parting == alerts.receipt && alerts.parting != nil)
        alerts.holdsParting = true
        let farewell = Task { await alerts.part() }
        await clock.waitForSleepers()
        clock.advance(by: AlertCoordinator.partingTime)
        await clock.waitForSleepers()
        #expect(alerts.parting != nil)
        alerts.holdsParting = false
        clock.advance(by: AlertCoordinator.partingTime)
        await farewell.value
        #expect(alerts.parting == nil && alerts.receipt != nil, "the Questions page still says it")
    }

    @Test("closed without an answer, the window has nothing to say")
    func dismissedQuestionPartsAtOnce() async {
        await ask([sampleRequest()])
        alerts.dismissCurrent()
        #expect(alerts.parting == nil)
        await alerts.part()
    }

    @Test("many answers in a short time bring the offer to stop asking, which closes what waits")
    func manyQuestionsOfferToStopAsking() async {
        await ask((0..<4).map { sampleRequest(host: "\($0).example.org") })
        #expect(!alerts.offersToStopAsking)
        alerts.enqueue(sampleRequest(host: "fifth.example.org"))
        #expect(alerts.offersToStopAsking, "five wait at once")
        for _ in 0..<4 { await alerts.submit(.deny) }
        #expect(!alerts.offersToStopAsking)
        await alerts.submit(.deny)
        #expect(alerts.offersToStopAsking, "five answers in a row")
        alerts.enqueue(sampleRequest(host: "another.example.org"))
        alerts.stopAsking()
        #expect(alerts.queue.pending.isEmpty && !alerts.offersToStopAsking)
    }

    @Test("a waiting question comes forward when it is clicked, and its buttons settle first")
    func waitingQuestionComesForward() async {
        let requests = [sampleRequest(), sampleRequest(host: "b.example.org"), sampleRequest(host: "c.example.org")]
        await ask(requests)
        clock.advance(by: AlertCoordinator.settle)
        await alerts.settle()
        #expect(!alerts.isSettling)
        alerts.bringForward(requests[2].id)
        #expect(alerts.queue.pending.map(\.id) == [requests[2].id, requests[0].id, requests[1].id])
        #expect(alerts.isSettling)
    }

    @Test("a line that a question took away under the pointer does not keep the next one")
    func aLineTakenAwayDoesNotKeepTheNextOne() async {
        await ask([sampleRequest()])
        await alerts.submit(.deny)
        alerts.holdsParting = true
        alerts.enqueue(sampleRequest(host: "b.example.org"))
        await alerts.submit(.deny)
        let farewell = Task { await alerts.part() }
        await clock.waitForSleepers()
        clock.advance(by: AlertCoordinator.partingTime)
        await farewell.value
        #expect(alerts.parting == nil)
    }

    @Test("answers from before the clock was set back do not count as many in a short time")
    func answersBeforeTheClockWasSetBackDoNotCount() async {
        await ask((0..<7).map { sampleRequest(host: "\($0).example.org") })
        for _ in 0..<4 { await alerts.submit(.deny) }
        clock.setWallClock(to: clock.now().addingTimeInterval(-3_600))
        await alerts.submit(.deny)
        #expect(!alerts.isFlooded)
    }
}
