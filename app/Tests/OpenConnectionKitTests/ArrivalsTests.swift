import Testing

@testable import OpenConnectionKit

/// The items of one drop, collected.
@MainActor
struct ArrivalsTests {
    @Test("items are handed on once, together, in the order they were dragged, without the ones that could not be read")
    func itemsAreHandedOnTogetherInOrder() {
        var handed: [[Carried]] = []
        let arrivals = Arrivals(expected: 3) { handed.append($0) }
        arrivals.arrived(.site("c.example.com"), at: 2)
        arrivals.arrived(nil, at: 1)
        #expect(handed.isEmpty, "one is still on its way")
        arrivals.arrived(.site("a.example.com"), at: 0)
        #expect(handed == [[.site("a.example.com"), .site("c.example.com")]])
        arrivals.arrived(.site("late.example.com"), at: 0)
        #expect(handed.count == 1)
    }
}
