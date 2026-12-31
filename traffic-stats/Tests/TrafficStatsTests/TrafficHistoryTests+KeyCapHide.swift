import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// BUG-MON-05: `bump` sends a key to "(other)" when the bucket is full, `unbump` used to look only at whether the key exists by then.
extension TrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    private func opened(_ id: String, process: String, bytes: UInt64) -> [TrafficEvent] {
        [
            .open(at: t0, connectionID: id, codeIdentity: process, outcome: .allowed),
            .data(at: t0, connectionID: id, bytesIn: bytes, bytesOut: 0)
        ]
    }

    private func other(_ history: TrafficHistory) -> UInt64 {
        history.topProcesses(windowSeconds: 60, limit: 20).first { $0.name == "(other)" }?.counters.bytesIn ?? 0
    }

    @Test("hiding a connection that overflowed takes its share from other not from the key added later")
    func hidingAConnectionThatOverflowedTakesItsShareFromOtherNotFromTheKeyAddedLater() throws {
        var configuration = HistoryConfiguration()
        configuration.maxKeysPerBucket = 4
        var history = try TrafficHistory(configuration: configuration)
        func apply(_ events: [TrafficEvent]) { for e in events { #expect(history.apply(.event(e)) == nil) } }
        // One bucket holds `all` and three process keys: full.
        for (i, name) in ["x1", "x2", "x3"].enumerated() { apply(opened("c-\(name)", process: "/\(name)", bytes: UInt64(1 + i))) }
        // "/a" is not in the bucket and the bucket is full: its share goes to "(other)".
        apply(opened("c-a", process: "/a", bytes: 1000))
        // Hiding the x connections makes room.
        #expect(history.hide(connectionIDs: ["c-x1", "c-x2", "c-x3"]) == 3)
        // Another connection of "/a" now finds the bucket not full and gets its own key.
        apply(opened("c-a2", process: "/a", bytes: 5))
        let before = history.counters(.process, name: "/a", windowSeconds: 60)
        #expect(before.bytesIn == 5)
        #expect(other(history) == 1000)
        // Hiding c-a must remove the 1000 bytes from "(other)" and leave the 5 of c-a2 on "/a".
        #expect(history.hide(connectionIDs: ["c-a"]) == 1)
        #expect(history.counters(.process, name: "/a", windowSeconds: 60).bytesIn == 5)
        #expect(other(history) == 0)
        #expect(history.counters(.hidden, windowSeconds: 60).bytesIn == 1000 + 1 + 2 + 3)
    }
}

extension TrafficHistoryTests {
    @Test("a share that was rolled into other is taken from there although the key came back later")
    func aShareRolledIntoOtherIsTakenFromThereAlthoughTheKeyCameBackLater() {
        let (first, second) = (UserTrafficHistory.key(.domain, 1), UserTrafficHistory.key(.domain, 2))
        let other = UserTrafficHistory.otherKey(of: second)
        var tier = TierBuckets()
        tier.add(Counters(bytesIn: 1), to: first, at: 0, cap: .perKind(1))
        tier.rollIn(CounterMap(second, Counters(bytesIn: 44, connections: 1)), at: 0, cap: .perKind(1))
        // The first key goes, and the second is named after all.
        tier.subtract(Counters(bytesIn: 1), from: first, at: 0)
        tier.rollIn(CounterMap(second, Counters(connections: 1)), at: 0, cap: .perKind(1))
        tier.subtract(Counters(bytesIn: 44, connections: 1), from: second, at: 0)
        let left = [tier.buckets[0]?[second], tier.buckets[0]?[other]].compactMap { $0 }.reduce(into: Counters()) { $0.add($1) }
        #expect(left == Counters(connections: 1))
    }
}
