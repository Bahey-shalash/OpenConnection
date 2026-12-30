import Observation
import Synchronization
import Testing

@testable import OpenConnectionKit

/// Counts observation callbacks, which arrive off the main actor's isolation.
final class Calls: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func add() { value.withLock { $0 += 1 } }
    /// Counts the next change of anything that `read` reads, as a view would hear of it.
    @MainActor static func ofChange(in read: () -> Void) -> Calls {
        let calls = Calls()
        withObservationTracking(read) { calls.add() }
        return calls
    }
}

/// A value that is worked out once per change of what it is made from.
@MainActor struct KeptTests {
    @Observable final class Source { var numbers = [1, 2, 3] }

    @Test("many reads work the value out once, and a change once more")
    func manyReadsWorkTheValueOutOnce() {
        let source = Source()
        let sum = Kept<Bool, Int>()
        func read() -> Int { sum.value { source.numbers.reduce(0, +) } }
        #expect([read(), read(), read()] == [6, 6, 6])
        #expect(sum.timesWorkedOut == 1)
        source.numbers = [1, 2, 3]
        #expect(read() == 6 && sum.timesWorkedOut == 1, "the same numbers again are no change")
        source.numbers = [4]
        #expect(read() == 4 && read() == 4 && sum.timesWorkedOut == 2)
    }

    @Test("a reader that got the kept value still hears of every change")
    func readerOfTheKeptValueHearsOfChanges() {
        let source = Source()
        let sum = Kept<Bool, Int>()
        func read() -> Int { sum.value { source.numbers.reduce(0, +) } }
        _ = read()
        for round in 1...3 {
            let calls = Calls.ofChange { _ = read() }
            source.numbers.append(round)
            // The reader that made the value hears it from the numbers and from the kept value: twice, for one layout.
            #expect(calls.count > 0, "round \(round)")
        }
        #expect(read() == 12)
    }

    @Test("one kept value may be made from another")
    func oneKeptValueMayBeMadeFromAnother() {
        let source = Source()
        let sum = Kept<Bool, Int>()
        let text = Kept<Bool, String>()
        func read() -> String { text.value { "\(sum.value { source.numbers.reduce(0, +) })" } }
        #expect(read() == "6")
        _ = read()
        let calls = Calls.ofChange { _ = read() }
        source.numbers = [9]
        #expect(calls.count == 1)
        #expect(read() == "9" && text.timesWorkedOut == 2 && sum.timesWorkedOut == 2)
    }

    @Test("another key works the value out again")
    func anotherKeyWorksTheValueOutAgain() {
        let kept = Kept<Int, Int>()
        #expect(kept.value(for: 1) { 10 } == 10)
        #expect(kept.value(for: 2) { 20 } == 20)
        #expect(kept.value(for: 2) { 30 } == 20)
    }

    /// Without a window nobody reads the lists again, so what they were made from would stay in memory all day.
    @Test("an outdated value does not stay in memory, nor one that is let go")
    func outdatedValueDoesNotStay() {
        final class Heavy {}
        let source = Source()
        let kept = Kept<Bool, Heavy>()
        weak var heavy: Heavy?
        func read() {
            heavy = kept.value {
                _ = source.numbers
                return Heavy()
            }
        }
        read()
        #expect(heavy != nil)
        source.numbers = []
        #expect(heavy == nil, "a change lets go of it")
        read()
        #expect(heavy != nil)
        let calls = Calls.ofChange { read() }
        kept.forget()
        #expect(heavy == nil && calls.count == 1)
    }
}
