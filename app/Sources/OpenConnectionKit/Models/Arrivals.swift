/// Collects the items of one drop, which arrive one by one and in any order, and hands them on together in the order they were dragged.
@MainActor final class Arrivals {
    private var items: [Int: Carried] = [:]
    private var missing: Int
    private let done: ([Carried]) -> Void

    init(expected: Int, done: @escaping ([Carried]) -> Void) {
        missing = expected
        self.done = done
    }
    /// `item` is nil when it could not be read.
    func arrived(_ item: Carried?, at place: Int) {
        guard missing > 0 else { return }
        items[place] = item
        missing -= 1
        if missing == 0 { done(items.sorted { $0.key < $1.key }.map(\.value)) }
    }
}
