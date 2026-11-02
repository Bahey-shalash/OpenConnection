import Foundation
import Testing

@testable import AgentClient

/// The one-shot gate that resolves a request exactly once, whichever of reply, timeout, cancel and disconnect comes first.
struct ReplyGateTests {
    @Test("a gate cancelled before its continuation, and a race of completions, resume exactly once")
    func gateCancellationBeforeContinuationAndCompletionRaces() async throws {
        let counter = LockedCount()
        let early = ReplyGate { counter.increment() }
        early.finish(.failure(CancellationError()))
        await #expect(throws: CancellationError.self, "Expected cancellation") {
            let _: Data = try await withCheckedThrowingContinuation { continuation in _ = early.install(continuation) }
        }
        early.finish(.success(Data()))
        #expect(counter.get() == 1)
        let races = LockedCount()
        let gate = ReplyGate { races.increment() }
        let result: Data = try await withCheckedThrowingContinuation { continuation in
            gate.install(continuation)
            DispatchQueue.concurrentPerform(iterations: 100) { _ in gate.finish(.success(Data([7]))) }
        }
        #expect(result == Data([7]))
        #expect(races.get() == 1)
    }
}
