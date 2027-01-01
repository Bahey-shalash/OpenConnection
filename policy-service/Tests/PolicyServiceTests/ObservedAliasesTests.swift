import Foundation
import Testing

@testable import PolicyService

/// The names behind a name, as the DNS proxy last told them.
struct ObservedAliasesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("the last answer counts, for a day, whatever the spelling of the name")
    func theLastAnswerCountsForADay() {
        var observed = ObservedAliases()
        observed.record(["old.example"], of: "www.shop.example", userID: 1, at: now)
        observed.record(["a.example", "b.example"], of: "WWW.Shop.example.", userID: 1, at: now)
        observed.record([], of: "www.shop.example", userID: 1, at: now)
        #expect(observed.aliases(of: "www.shop.example", userID: 1, now: now) == ["a.example", "b.example"])
        #expect(observed.aliases(of: "www.shop.example", userID: 2, now: now) == nil)
        #expect(observed.aliases(of: "www.shop.example", userID: 1, now: now.addingTimeInterval(NameConfirmations.lifetime)) == nil)
    }

    @Test("a full table drops the oldest names")
    func aFullTableDropsTheOldest() {
        var observed = ObservedAliases()
        for index in 0...ObservedAliases.maximumEntries {
            observed.record(["x.example"], of: "n\(index).example", userID: 1, at: now.addingTimeInterval(Double(index)))
        }
        let later = now.addingTimeInterval(Double(ObservedAliases.maximumEntries))
        #expect(observed.aliases(of: "n0.example", userID: 1, now: later) == nil)
        #expect(observed.aliases(of: "n\(ObservedAliases.maximumEntries).example", userID: 1, now: later) == ["x.example"])
    }
}
