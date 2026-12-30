import Foundation
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// The held-flow rules on their own, without NetworkExtension (SRP-PLAT-01, TST-PLAT-01). The provider tests pin the same rules
/// through `handleNewFlow`. Time is a `ManualClock`: no timer here ever fires.
struct FlowDecisionTableTests {
    private let clock = ManualClock()
    private func timer() -> ClockTimer { ClockTimer(after: 60, clock: clock, queue: .main) {} }
    private func table(holding ids: [UUID]) -> FlowDecisionTable<String> {
        var table = FlowDecisionTable<String>()
        for id in ids { table.hold(id, flow: id.uuidString, at: 0, timeout: timer()) }
        return table
    }

    /// F03: the 257th flow is refused as `pendingFull`; a flow already held is refused as `duplicateFlow`.
    @Test("the table holds 256 flows and refuses duplicates")
    func theTableHolds256FlowsAndRefusesDuplicates() {
        let ids = (0..<256).map { _ in UUID() }
        var table = table(holding: Array(ids.dropLast()))
        #expect(table.refusal(for: ids[255]) == nil)
        #expect(table.refusal(for: ids[0]) == .duplicateFlow)
        table.hold(ids[255], flow: "last", at: 0, timeout: timer())
        #expect(table.count == 256)
        #expect(table.refusal(for: UUID()) == .pendingFull)
    }

    /// K33 (BUG-PLAT-05): an answer that comes before `handleNewFlow` returns is kept for it to return; nothing is resumed.
    @Test("an answer before the return is returned by handleNewFlow")
    func anAnswerBeforeTheReturnIsReturnedByHandleNewFlow() {
        let id = UUID()
        var table = table(holding: [id])
        #expect(table.answer(id, with: .deny) == nil, "not paused yet: handleNewFlow returns it")
        #expect(table.answer(id, with: .allow) == nil, "a second answer changes nothing")
        #expect(table.returnFromNewFlow(id) == .verdict(.deny))
        #expect(!table.holds(id))
    }

    /// A flow the policy forbids after it answered and before `handleNewFlow` returns is denied; a flow without an answer keeps waiting.
    @Test("a revoked allow is returned as a deny")
    func aRevokedAllowIsReturnedAsADeny() {
        let (allowed, waiting) = (UUID(), UUID())
        var table = table(holding: [allowed, waiting])
        #expect(table.answer(allowed, with: .allow) == nil)
        table.revoke(allowed)
        table.revoke(waiting)
        #expect(table.returnFromNewFlow(allowed) == .verdict(.deny))
        #expect(table.returnFromNewFlow(waiting) == .pause)
    }

    /// F11: after the pause the first answer resumes the flow once; a late or duplicate one finds nothing.
    @Test("the paused flow is resumed by the first answer only")
    func thePausedFlowIsResumedByTheFirstAnswerOnly() {
        let id = UUID()
        var table = table(holding: [id])
        #expect(table.returnFromNewFlow(id) == .pause)
        #expect(table.answer(id, with: .allow) == id.uuidString)
        #expect(table.answer(id, with: .deny) == nil)
        #expect(table.returnFromNewFlow(id) == .released)
    }

    /// F09, F10: a failed bridge leaves the flows without an answer to the next one, and a stop lets go of every flow.
    @Test("unanswered flows are left to the next bridge and a stop lets go of every flow")
    func unansweredFlowsAndRemoveAll() {
        let answered = UUID()
        let paused = UUID()
        let waiting = UUID()
        var table = table(holding: [answered, paused, waiting])
        _ = table.answer(answered, with: .allow)
        #expect(table.returnFromNewFlow(paused) == .pause)
        #expect(Set(table.unanswered.map(\.id)) == [paused, waiting])
        #expect(Set(table.removeAll()) == [answered, paused, waiting])
        #expect(table.count == 0)
        #expect(Mirror(reflecting: table).children.count == 0, "the table reflects as its held flows")
    }

    /// The next bridge is asked about the oldest flow first and hears what each one used of its time.
    @Test("the flows that wait for the next bridge come oldest first, with the time they waited and their open question")
    func theFlowsThatWaitForTheNextBridgeComeOldestFirst() {
        let ids = (0..<5).map { _ in UUID() }
        var table = FlowDecisionTable<String>()
        for (age, id) in ids.enumerated().reversed() { table.hold(id, flow: "", at: 10 - TimeInterval(age), timeout: timer()) }
        table.noteOpenQuestions([ids[4], UUID()])
        #expect(table.unanswered.map(\.id) == ids.reversed())
        #expect(table.earlierWait(of: ids[4], at: 11) == EarlierWait(duration: 5, questionWasOpen: true))
        #expect(table.earlierWait(of: ids[0], at: 11) == EarlierWait(duration: 1, questionWasOpen: false))
        #expect(table.questionWasOpen(ids[4]) && !table.questionWasOpen(ids[0]))
        #expect(table.count == 5, "an unknown flow is not added")
    }

    /// F08: the backstop is 30 s for TCP and 8 s for every other transport.
    @Test(
        "the backstop of a held flow is thirty seconds for TCP and eight for every other transport",
        arguments: [(CapturedFlow.Transport.tcp, 30.0), (.udp, 8), (.icmp, 8), (.other, 8)])
    func backstopIsThirtySecondsForTCPAndEightOtherwise(transport: CapturedFlow.Transport, seconds: TimeInterval) {
        #expect(FlowDecisionTable<String>.backstop(for: transport) == seconds)
    }
}
