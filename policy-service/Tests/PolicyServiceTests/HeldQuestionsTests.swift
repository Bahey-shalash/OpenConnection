import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import PolicyService

/// Questions during a Focus: refused once, collected once, never an allow, and gone from the list when something else answers them.
struct HeldQuestionsTests {
    private let me = AgentPrincipal(userID: 501, sessionID: "1")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func coordinator(_ policy: Policy = Policy(rules: []), observer: DecisionRecorder? = nil) throws -> PolicyCoordinator {
        try PolicyCoordinator(policy: policy, clock: ManualClock(now: start), observer: observer)
    }
    private func flow(_ id: String, path: String = "/bin/a", user: UInt32 = 501, address: String = "192.0.2.7", localPort: UInt16? = nil) -> Flow {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: path, instanceID: "p"), userID: user, direction: .outgoing, transport: .tcp, remoteAddress: address,
            remotePort: 443, timestamp: start)
        flow.loginSessionID = "1"
        flow.localPort = localPort
        return flow
    }
    private func decided(_ evaluation: Evaluation) -> ServiceDecision? {
        if case .decided(let decision) = evaluation { return decision }
        return nil
    }

    @Test("a question is refused and collected, equal ones once, and the next attempt after the Focus asks")
    func refusedAndCollected() async throws {
        let decisions = DecisionRecorder()
        let c = try coordinator(observer: decisions)
        await c.setQuestionHolders([501: true])
        for number in 0..<5 {
            let decision = try #require(decided(try await c.evaluate(flow("r\(number)", localPort: UInt16(number)), principal: me)))
            #expect(decision.action == .deny)
            #expect(decision.reason == TrafficControls.heldReason)
        }
        _ = try await c.evaluate(flow("b", path: "/bin/b"), principal: me)
        #expect(await c.pendingCount == 0)
        #expect(await c.heldQuestionCount(for: 501) == 2)
        #expect(await c.takeHeldQuestions(for: 501).isEmpty, "not while the Focus is on")

        await c.setQuestionHolders([:])
        let review = await c.takeHeldQuestions(for: 501)
        #expect(review.map(\.flow.id) == ["r0", "b"])
        #expect(review.map(\.attempts) == [5, nil])
        #expect(await c.takeHeldQuestions(for: 501).isEmpty, "handed over once")
        #expect(decisions.events.allSatisfy { $0.decision.action == .deny })
        #expect(await c.decision(for: "r0")?.action == .deny, "what was refused stays refused")
        await #expect(throws: ServiceError.stalePrompt, "it cannot be answered as a waiting question") {
            try await c.respond(token: review[0].token, action: .allow, principal: me)
        }
        #expect(decided(try await c.evaluate(flow("again"), principal: me)) == nil, "it asks")
    }

    @Test("a program that starts anew for every attempt is one question")
    func startedAnew() async throws {
        let c = try coordinator()
        await c.setQuestionHolders([501: true])
        for run in 0..<3 {
            var attempt = flow("r\(run)")
            attempt.process.instanceID = "run \(run)"
            _ = try await c.evaluate(attempt, principal: me)
        }
        await c.setQuestionHolders([:])
        #expect(await c.takeHeldQuestions(for: 501).map(\.attempts) == [3])
    }

    @Test("rules, lists, the mode and the switches decide as before")
    func theRestIsUnchanged() async throws {
        let allow = Rule(id: "allow", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        let deny = Rule(id: "deny", action: .deny, destination: Destination(.ip, "192.0.2.2"))
        let c = try coordinator(Policy(rules: [allow, deny]))
        await c.setQuestionHolders([501: true])
        #expect(decided(try await c.evaluate(flow("1", address: "192.0.2.1"), principal: me))?.ruleID == "allow")
        #expect(decided(try await c.evaluate(flow("2", address: "192.0.2.2"), principal: me))?.ruleID == "deny")
        try await c.replacePolicy(Policy(rules: [], mode: .silentAllow))
        #expect(decided(try await c.evaluate(flow("3"), principal: me))?.action == .allow, "the mode does not ask")
        await c.setControls(TrafficControls(blockAllTraffic: true))
        #expect(decided(try await c.evaluate(flow("4"), principal: me))?.reason == TrafficControls.blockedReason)
        #expect(await c.heldQuestionCount(for: 501) == 0)
    }

    @Test("what a rule answers meanwhile is not reviewed")
    func answeredMeanwhile() async throws {
        let c = try coordinator()
        await c.setQuestionHolders([501: true])
        _ = try await c.evaluate(flow("1", address: "192.0.2.1"), principal: me)
        _ = try await c.evaluate(flow("2", address: "192.0.2.2"), principal: me)
        try await c.replacePolicy(Policy(rules: [Rule(id: "deny", action: .deny, destination: Destination(.ip, "192.0.2.1"))]), pending: .reevaluate)
        await c.setQuestionHolders([:])
        #expect(await c.takeHeldQuestions(for: 501).map(\.flow.id) == ["2"])
    }

    @Test("only the person's own questions wait, and an administrator's those of macOS's services too")
    func whoseQuestions() async throws {
        let c = try coordinator()
        let other = AgentPrincipal(userID: 502, sessionID: "1")
        let root = AgentPrincipal(userID: 0, sessionID: "1")
        await c.setQuestionHolders([501: false])
        #expect(decided(try await c.evaluate(flow("mine"), principal: me))?.action == .deny)
        #expect(decided(try await c.evaluate(flow("theirs", user: 502), principal: other)) == nil)
        #expect(decided(try await c.evaluate(flow("root 1", user: 0), principal: root)) == nil, "nobody holds for a service without its administrator")
        await c.setQuestionHolders([501: true])
        #expect(decided(try await c.evaluate(flow("root 2", user: 0, address: "192.0.2.8"), principal: root))?.action == .deny)
        #expect(await c.heldQuestionCount(for: 501) == 2)
    }

    @Test("a question already on screen stays there and is not collected as well")
    func alreadyOnScreen() async throws {
        let c = try coordinator()
        #expect(decided(try await c.evaluate(flow("1"), principal: me)) == nil)
        await c.setQuestionHolders([501: true])
        #expect(await c.outstandingPrompts(for: me).count == 1)
        #expect(decided(try await c.evaluate(flow("2"), principal: me))?.action == .deny)
        #expect(await c.heldQuestionCount(for: 501) == 0)
    }

    @Test("a program that tries many servers pushes out its own questions, not those of others")
    func theListIsBounded() async throws {
        let c = try coordinator()
        await c.setQuestionHolders([501: true])
        _ = try await c.evaluate(flow("quiet", path: "/bin/quiet"), principal: me)
        for number in 0..<(HeldQuestions.maximum + 20) {
            _ = try await c.evaluate(flow("n\(number)", path: "/bin/busy", address: "198.51.100.\(number)"), principal: me)
        }
        await c.setQuestionHolders([:])
        let review = await c.takeHeldQuestions(for: 501)
        #expect(review.count == HeldQuestions.maximum)
        #expect(review.first?.flow.id == "quiet")
        #expect(review.last?.flow.id == "n\(HeldQuestions.maximum + 19)")
    }
}
