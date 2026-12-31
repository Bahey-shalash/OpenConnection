import AgentClient
import Foundation
import PolicyCore
import PolicyService
import Testing

@testable import OpenConnectionKit

/// An alert whose source is the service: the service stores the rule and fills its tokens, and its refusals come back as words.
extension AlertCoordinatorTests {
    private func serviceCoordinator(_ request: AlertRequest, store: RuleStore = makeStore()) async -> (AlertCoordinator, RuleStoringSource, RuleStore) {
        let source = RuleStoringSource([request])
        let c = AlertCoordinator()
        c.context.source = source
        c.context.authoring = store.repository
        c.context.settings = { store.settings.alert }
        c.context.activeProfileID = { store.activeProfileID }
        await c.refresh()
        return (c, source, store)
    }
    private func serviceRequest() -> AlertRequest {
        AlertRequest(
            flowID: "f", processPath: "/usr/bin/curl", remoteAddress: "203.0.113.7", remotePort: 443, verifiedHostnames: ["files.example.org"],
            serviceFillsTokens: true)
    }

    @Test("the rule goes to the service without tokens and is not saved twice")
    func ruleGoesToTheServiceWithoutTokensAndIsNotSavedTwice() async throws {
        let (c, source, store) = await serviceCoordinator(serviceRequest())
        #expect(AlertRuleBuilder.lifetimes(for: c.queue.current!).contains(.untilQuit), "the service supplies the process instance")
        c.queue.choice.scope = .host
        c.queue.choice.lifetime = .untilQuit
        await c.submit(.allow)
        let received = await source.received
        #expect(received.count == 1)
        let rule = try #require(received[0].1)
        #expect(rule.lifetime?.kind == .untilProcessExit)
        #expect(rule.lifetime?.token == nil, "the service fills the token")
        #expect(store.rules.isEmpty, "the service stores the rule, the local store must not")
        #expect(c.status.contains("saved by the service"))
        #expect(c.queue.pending.isEmpty)
    }

    @Test("answering once sends no rule")
    func answeringOnceSendsNoRule() async {
        let (c, source, _) = await serviceCoordinator(serviceRequest())
        c.queue.choice.lifetime = .once
        await c.submit(.deny)
        let received = await source.received
        #expect(received.count == 1)
        #expect(received[0].1 == nil)
    }

    @Test("a rejected rule keeps the prompt and shows the reason")
    func rejectedRuleKeepsThePromptAndShowsTheReason() async {
        let (c, source, _) = await serviceCoordinator(serviceRequest())
        await source.setFailure(AgentClientError.service(.invalid("Invalid hostname for r1")))
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        #expect(c.queue.pending.count == 1)
        #expect(c.status.contains("did not accept the rule"))
        #expect(c.status.contains("Invalid hostname for r1"))
        #expect(c.status.contains("still waiting"))
        let reason = c.status
        #expect(c.problem == reason, "the question itself says why it is still there")
        await c.refresh()
        #expect(c.problem == reason, "the next look at the service does not wipe the reason away")
        await c.submit(.allow)
        #expect(c.answersFailed == 2, "the same reason again is shown and said again")
        await source.setFailure(nil)
        await c.submit(.allow)
        #expect(c.problem == nil)
    }

    @Test("a missing writer authorization and a stale prompt are reported")
    func missingWriterAuthorizationAndAStalePromptAreReported() async {
        let (c, source, _) = await serviceCoordinator(serviceRequest())
        await source.setFailure(AgentClientError.service(.unauthorized))
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        #expect(c.status.contains("may not write"))
        #expect(c.queue.pending.count == 1)
        await source.setFailure(AgentClientError.service(.stalePrompt))
        await c.submit(.allow)
        #expect(c.queue.pending.isEmpty)
        #expect(c.status.contains("already answered"))
    }

    @Test("a storage failure is reported after the answer was applied")
    func storageFailureIsReportedAfterTheAnswerWasApplied() async {
        let (c, source, _) = await serviceCoordinator(serviceRequest())
        await source.setOutcome(PromptOutcome(ruleStored: false, ruleError: "storage-failure"))
        c.queue.choice.lifetime = .forever
        await c.submit(.deny)
        #expect(c.queue.pending.isEmpty)
        #expect(c.status.contains("did not store the rule: storage-failure"))
    }

    /// The status is only on screen when nothing else is, so the answer's receipt carries the failure.
    @Test("the receipt of an answer says when its rule was not saved, and VoiceOver hears it")
    func theReceiptSaysWhenTheRuleWasNotSaved() async throws {
        let (c, source, _) = await serviceCoordinator(serviceRequest())
        await source.setOutcome(PromptOutcome(ruleStored: false, ruleError: "storage-failure"))
        c.queue.choice.lifetime = .forever
        await c.submit(.deny)
        let receipt = try #require(c.receipt)
        #expect(receipt.unsaved?.contains("storage-failure") == true)
        #expect(c.spokenAnswer.text?.contains("storage-failure") == true)
    }

    @Test("the receipt of a saved answer reports no failure")
    func theReceiptOfASavedAnswerReportsNoFailure() async throws {
        let (c, source, _) = await serviceCoordinator(serviceRequest())
        await source.setOutcome(PromptOutcome(ruleStored: true, ruleID: "prompt-1"))
        c.queue.choice.lifetime = .forever
        await c.submit(.deny)
        let receipt = try #require(c.receipt)
        #expect(receipt.unsaved == nil)
    }

    @Test("the reason an answer failed leaves with its question")
    func theReasonAnAnswerFailedLeavesWithItsQuestion() async {
        let (c, source, _) = await serviceCoordinator(serviceRequest())
        await source.setFailure(AgentClientError.service(.unauthorized))
        await c.submit(.allow)
        #expect(c.problem != nil)
        let next = serviceRequest()
        await source.setRequests([next])
        await c.refresh()
        #expect(c.queue.current?.id == next.id)
        #expect(c.problem == nil)
    }
}
