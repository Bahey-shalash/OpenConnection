import Foundation
import SharedTestSupport
import Testing

@testable import ProcessIdentityBoundary

/// CC-IDN-02: every reason for naming no responsible process is told apart and, when it is a failure, logged. What `identity` answers
/// is what it answered before.
struct ResponsibleProcessMissTests {
    private typealias Fakes = ResponsibleProcessFakes

    private func miss(_ env: ResponsibleProcess.Environment, token: Data = ResponsibleProcessFakes.token(pid: 200)) -> ResponsibleProcessMiss? {
        if case .failure(let miss) = ResponsibleProcess.lookup(forAuditToken: token, environment: env) { miss } else { nil }
    }

    /// What `identity` logs for one lookup, and what it answers.
    private func logged(_ env: ResponsibleProcess.Environment) -> (found: ResolvedProcessIdentity?, misses: [ResponsibleProcessMiss]) {
        let box = LockedBox<[ResponsibleProcessMiss]>([])
        let found = ResponsibleProcess.identity(forAuditToken: Fakes.token(pid: 200), environment: env) { box.value.append($0) }
        return (found, box.value)
    }

    private static let answers: [(Int32, ResponsibleProcessMiss)] = [(200, .ownResponsible), (1, .launchd)]

    @Test("a process with no one else responsible is an answer, not a failure", arguments: answers)
    func noOtherResponsibleIsNotAFailure(responsible: Int32, expected: ResponsibleProcessMiss) {
        let env = Fakes.environment(responsible: responsible)
        #expect(miss(env) == expected)
        #expect(!expected.isFailure)
        let outcome = logged(env)
        #expect(outcome.found == nil)
        #expect(outcome.misses.isEmpty, "the usual case of most programs is not logged")
    }

    @Test("each failure has its own reason")
    func eachFailureHasItsOwnReason() {
        #expect(miss(Fakes.environment(), token: Data([1, 2, 3])) == .invalidToken(.invalidTokenLength(expected: 32, actual: 3)))
        #expect(miss(Fakes.environment(responsible: nil)) == .noResponsibleRecord)
        #expect(miss(Fakes.environment(starts: { _, _ in nil })) == .startTimeUnavailable)
        #expect(miss(Fakes.environment(starts: { pid, _ in pid == 100 ? 3_000 : 2_000 })) == .startedAfterChild)
        #expect(miss(Fakes.environment(tokenFor: { _ in nil })) == .tokenUnavailable)
        #expect(miss(Fakes.environment(tokenFor: { _ in Fakes.token(pid: 555) })) == .tokenForAnotherProcess)
        #expect(miss(Fakes.environment(starts: { pid, n in pid == 100 ? (n == 0 ? 1_000 : 1_500) : 2_000 })) == .changedDuringLookup)
        #expect(miss(Fakes.environment(alive: { _ in false })) == .exited)
        #expect(miss(Fakes.environment(resolve: { _ in nil })) == .identityUnavailable)
        #expect(miss(Fakes.environment(resolve: { _ in try? Fakes.identity(Fakes.token(pid: 101, version: 7)) })) == .identityMismatch)
    }

    @Test("a failure is logged once, and the answer is still nil")
    func failureIsLoggedOnce() {
        let outcome = logged(Fakes.environment(alive: { _ in false }))
        #expect(outcome.found == nil)
        #expect(outcome.misses == [.exited])
    }

    @Test("a successful lookup logs nothing")
    func successLogsNothing() {
        let outcome = logged(Fakes.environment())
        #expect(outcome.found?.subject.pid == 100)
        #expect(outcome.misses.isEmpty)
    }
}
