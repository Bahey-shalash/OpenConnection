import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import PolicyService

/// The filter's open call for the decision of a waiting flow (`nextProviderDecision`).
extension PolicyCoordinatorTests {
    /// What ends the wait, and the action the call then answers with; nil for none.
    enum WaitEnd: CaseIterable {
        case answer, expiry, newPolicy, stop, retirement, laterCall, closedConnection
        var action: Action? {
            switch self {
            case .answer: .allow
            case .expiry, .newPolicy, .stop: .deny
            case .retirement, .laterCall, .closedConnection: nil
            }
        }
    }

    @Test("a wait for a decision ends with whatever ends the question", .timeLimit(.minutes(1)), arguments: WaitEnd.allCases)
    func waitEnds(with end: WaitEnd) async throws {
        let clock = ManualClock(now: now)
        let service = try PolicyCoordinator(policy: Policy(rules: []), askDuration: 30, clock: clock)
        let owner = UUID()
        guard case .pending(let prompt) = try await service.evaluateProvider(flow("a"), principal: principal, owner: owner) else {
            Issue.record("the flow must wait")
            return
        }
        let (waiting, isWaiting) = AsyncStream.makeStream(of: Void.self)
        let wait = Task {
            try await service.nextProviderDecision(for: "a", owner: owner) {
                isWaiting.yield()
                return true
            }
        }
        for await _ in waiting { break }
        var later: Task<ServiceDecision?, Error>?
        switch end {
        case .answer: _ = try await service.respond(token: prompt.token, action: .allow, principal: principal)
        case .expiry:
            clock.advance(by: 30)
            await service.expire(at: clock.now())
        case .newPolicy: try await service.replacePolicy(Policy(rules: [Rule(id: "deny", action: .deny)]), pending: .reevaluate)
        case .stop: await service.stop()
        case .retirement: await service.retireProvider(flowID: "a", owner: owner)
        case .laterCall: later = Task { try await service.nextProviderDecision(for: "a", owner: owner) { true } }
        case .closedConnection: await service.forgetCalls(owner: owner)
        }
        #expect(try await wait.value?.action == end.action)
        await service.stop()
        #expect(try await later?.value?.action == (end == .laterCall ? .deny : nil))
    }

    @Test("a decided flow is answered at once, a closed connection keeps no call, and another's flow is refused")
    func waitsThatDoNotStart() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock(now: now))
        let owner = UUID()
        _ = try await service.evaluateProvider(flow("a"), principal: principal, owner: owner)
        #expect(try await service.nextProviderDecision(for: "a", owner: owner) { false } == nil)
        await #expect(throws: ServiceError.unauthorized) { _ = try await service.nextProviderDecision(for: "a", owner: UUID()) { true } }
        await service.stop()
        #expect(try await service.nextProviderDecision(for: "a", owner: owner) { true }?.action == .deny)
    }
}
