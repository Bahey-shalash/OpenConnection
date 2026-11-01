import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Erasing the history (history-store-design.md, section 9, answer 2): rows, buckets, the destination table and the stored names go,
/// rule usage stays unless asked for.
extension TrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    @Test("erase removes everything but rule usage and counts what went away")
    func eraseRemovesEverythingButRuleUsageAndCountsWhatWentAway() throws {
        var h = try EraseHistoryFakes.filled()
        let erased = h.eraseHistory(includingRuleUsage: false)
        #expect(erased == ErasedHistory(connections: 2, destinations: 2, ruleUsage: 0))
        EraseHistoryFakes.expectNothingNamedIsLeft(h)
        #expect(h.ruleUsage("r1")?.matchCount == 2, "the open and the extra match")
        #expect(h.ruleUsage("r2")?.matchCount == 1)
        #expect(h.users == [0, 7], "a user with rule usage keeps its partition")
    }

    @Test("erase can take the rule usage too")
    func eraseCanTakeTheRuleUsageToo() throws {
        var h = try EraseHistoryFakes.filled()
        let erased = h.eraseHistory(includingRuleUsage: true)
        #expect(erased == ErasedHistory(connections: 2, destinations: 2, ruleUsage: 2))
        EraseHistoryFakes.expectNothingNamedIsLeft(h)
        #expect(h.allRuleUsage().isEmpty)
        #expect(h.users == [], "no partition is left with nothing in it")
    }

    @Test("the clock stays and new traffic is recorded afterwards")
    func theClockStaysAndNewTrafficIsRecordedAfterwards() throws {
        var h = try EraseHistoryFakes.filled()
        let watermark = h.now
        _ = h.eraseHistory(includingRuleUsage: false)
        #expect(h.now == watermark, "erasing does not turn the clock back")
        #expect(h.apply(.event(.open(at: t0 + 10, connectionID: "c1", codeIdentity: "/new", host: "new.example", outcome: .allowed))) == nil)
        #expect(h.connectionCount == 1, "a flow ID of the erased history is free to be used again")
        #expect(h.destinations(scope: .all).map(\.codeIdentity) == ["/new"])
        #expect(h.counters(.all).connections == 1)
    }

    @Test("an erase of an empty store changes nothing")
    func anEraseOfAnEmptyStoreChangesNothing() throws {
        var h = try TrafficHistory(configuration: EraseHistoryFakes.configuration, salt: Array(repeating: 9, count: 16))
        #expect(h.eraseHistory(includingRuleUsage: true) == ErasedHistory(connections: 0, destinations: 0, ruleUsage: 0))
        #expect(h.users == [])
    }
}
