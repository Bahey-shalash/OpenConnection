import Foundation
import Testing

@testable import PolicyService

/// The connections to end, per provider connection, and the one call each provider leaves open.
struct FlowEndingsTests {
    private let owner = UUID()

    @Test("an open call gets the next endings, and endings wait for a call")
    func anOpenCallGetsTheNextEndings() async {
        var endings = FlowEndings()
        let open = await withCheckedContinuation { call in
            endings.answer(call, for: owner)
            endings.add([], for: owner)
            endings.add(["other"], for: UUID())
            endings.add(["a", "b"], for: owner)
        }
        #expect(open == ["a", "b"])
        endings.add(["c"], for: owner)
        endings.add(["d"], for: owner)
        #expect(await withCheckedContinuation { endings.answer($0, for: owner) } == ["c", "d"])
    }

    @Test("waking answers the open call with nothing and keeps endings that wait")
    func wakingAnswersTheOpenCall() async {
        var endings = FlowEndings()
        let woken = await withCheckedContinuation { call in
            endings.answer(call, for: owner)
            endings.wake()
        }
        #expect(woken.isEmpty)
        endings.add(["a"], for: owner)
        endings.wake()
        #expect(await withCheckedContinuation { endings.answer($0, for: owner) } == ["a"])
    }

    @Test("a large ending goes over in batches")
    func aLargeEndingGoesOverInBatches() async {
        var endings = FlowEndings()
        let all = (0..<(FlowEndings.batch + 5)).map(String.init)
        endings.add(all, for: owner)
        let first = await withCheckedContinuation { endings.answer($0, for: owner) }
        let second = await withCheckedContinuation { endings.answer($0, for: owner) }
        #expect(first.count == FlowEndings.batch)
        #expect(first + second == all)
    }

    @Test("a closed connection ends the open call and forgets its endings")
    func aClosedConnectionEndsTheOpenCall() async {
        var endings = FlowEndings()
        let closed = await withCheckedContinuation { call in
            endings.answer(call, for: owner)
            endings.forget(owner)
        }
        #expect(closed.isEmpty)
        endings.add(["a"], for: owner)
        endings.forget(owner)
        let afterwards = await withCheckedContinuation { call in
            endings.answer(call, for: owner)
            endings.add(["b"], for: owner)
        }
        #expect(afterwards == ["b"], "a forgotten connection's endings are gone")
    }
}
