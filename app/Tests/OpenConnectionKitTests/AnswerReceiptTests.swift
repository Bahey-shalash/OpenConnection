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
        #expect(repository.policy.rules.map(\.action) == [.deny])
        graph.history.undo()
        #expect(receipt.action(in: repository) == .allow)
        try receipt.forget(in: repository, history: graph.history)
        #expect(repository.policy.rules.isEmpty)
        #expect(receipt.rule(in: repository) == nil)
        graph.history.undo()
        #expect(repository.policy.rules.count == 1)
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

    @Test("what was answered is forgotten when questions start again")
    func receiptGoesWhenQuestionsStartAgain() async {
        await ask([sampleRequest()])
        await alerts.submit(.deny)
        await alerts.refresh()
        #expect(alerts.receipt != nil, "it stays while nothing new comes")
        alerts.enqueue(sampleRequest(host: "later.example.org"))
        #expect(alerts.receipt == nil)
    }

    @Test("the picked duration starts the next question too, for ten minutes")
    func pickedDurationStaysForTheNextQuestion() async {
        await ask([sampleRequest(), sampleRequest(host: "b.example.org"), sampleRequest(host: "c.example.org")])
        let usual = alerts.queue.choice.lifetime
        alerts.queue.pick(.forever)
        await alerts.submit(.deny)
        #expect(alerts.queue.choice.lifetime == .forever)
        clock.advance(by: AlertQueue.remembersPick)
        await alerts.submit(.deny)
        #expect(alerts.queue.choice.lifetime == usual)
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

    @Test("the arrow keys move through what the answer counts for and stop at the ends")
    func arrowKeysMoveThroughTheScopes() async {
        await ask([sampleRequest()])
        let tokens = AlertPresentation.tokens(for: alerts.queue.current!, revealed: false)
        alerts.queue.select(tokens[0])
        alerts.queue.moveSelection(by: -1, among: tokens)
        #expect(alerts.queue.selectedTokenID == tokens[0].id)
        alerts.queue.moveSelection(by: 1, among: tokens)
        #expect(alerts.queue.selectedTokenID == tokens[1].id)
        for _ in tokens { alerts.queue.moveSelection(by: 1, among: tokens) }
        #expect(alerts.queue.selectedTokenID == tokens.last?.id)
    }
}
