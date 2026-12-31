import Foundation
import Testing

@testable import TrafficStats

/// The compact forms the history is held in: `CounterMap` in place of small dictionaries, and texts and row facts held once.
struct CompactStorageTests {
    private static let start: Int64 = 1_800_000_000
    private static let program = "/Applications/A Program With A Long Name.app/Contents/MacOS/Program"

    @Test("a counter map holds what a dictionary given the same changes holds, ordered by key")
    func aCounterMapDoesAsADictionaryDoes() {
        var map = CounterMap<UInt32>()
        var reference: [UInt32: Counters] = [:]
        var random: UInt64 = 7
        func next(_ bound: UInt64) -> UInt64 {
            random = random &* 6_364_136_223_846_793_005 &+ 1
            return (random >> 33) % bound
        }
        for _ in 0..<4_000 {
            let key = UInt32(next(64))
            let amount = Counters(bytesIn: next(1_000), connections: 1)
            switch next(5) {
            case 0:
                map[key] = amount
                reference[key] = amount
            case 1:
                map.removeValue(forKey: key)
                reference[key] = nil
            case 2:
                var other: [UInt32: Counters] = [:]
                for _ in 0..<next(8) { other[UInt32(next(96))] = amount }
                map.add(CounterMap(other))
                for (k, c) in other { reference[k, default: Counters()].add(c) }
            default:
                map[key, default: Counters()].add(amount)
                reference[key, default: Counters()].add(amount)
            }
            #expect(map[key] == reference[key] && map.count == reference.count)
        }
        #expect(map == CounterMap(reference))
        #expect(Array(map.keys) == reference.keys.sorted())
    }

    private func open(_ id: String, host: String, at: Int64, program: String = program) -> HistoryOperation {
        .event(
            .open(
                at: at, connectionID: id, codeIdentity: program, host: host, remoteAddress: "2001:db8:1234:5678:9abc:def0:1234:5678", remotePort: 443,
                outcome: .allowed,
                detail: ConnectionDetail(processInstanceID: "audit:1234567:89012345", verifiedHostnames: [host], startedAt: at)))
    }
    private func history() throws -> UserTrafficHistory { try UserTrafficHistory(configuration: .allTime, salt: Array(repeating: 1, count: 16)) }

    @Test("rows that agree share their facts, each keeping its own times, and a snapshot read back shares them again")
    func equalRowsShareTheirFacts() throws {
        var history = try history()
        let host = "a-server-with-a-long-name.example.com"
        for (index, id) in ["a", "b"].enumerated() { history.apply(open(id, host: host, at: Self.start + Int64(index))) }
        history.apply(open("c", host: "another-server-with-a-long-name.example.com", at: Self.start + 2))
        for copy in [history, try UserTrafficHistory.decodeSnapshot(history.encodeSnapshot(), configuration: .allTime)] {
            let (a, b, c) = (try #require(copy.connections["a"]), try #require(copy.connections["b"]), try #require(copy.connections["c"]))
            #expect(a.facts === b.facts && a.facts !== c.facts)
            #expect(a.detail?.startedAt == Self.start && b.detail?.startedAt == Self.start + 1)
            #expect(copy.encodeSnapshot() == history.encodeSnapshot())
        }
    }

    @Test("two spellings of an accented name stay apart, each shown as it came")
    func twoSpellingsStayApart() throws {
        var history = try history()
        let composed = "/Applications/Caf\u{e9} Con Leche.app/Contents/MacOS/Program"
        let decomposed = "/Applications/Cafe\u{301} Con Leche.app/Contents/MacOS/Program"
        history.apply(open("a", host: "host.example.com", at: Self.start, program: composed))
        history.apply(open("b", host: "host.example.com", at: Self.start, program: decomposed))
        history.shareValuesAnew()
        #expect(history.connections["a"]?.codeIdentity.utf8.elementsEqual(composed.utf8) == true)
        #expect(history.connections["b"]?.codeIdentity.utf8.elementsEqual(decomposed.utf8) == true)
    }

    @Test("a hidden row and rows that expired leave nothing in the shared values")
    func whatLeavesTheHistoryLeavesTheSharedValues() throws {
        var history = try history()
        let secret = "a-server-nobody-should-learn-of.example.com"
        history.apply(open("hidden", host: secret, at: Self.start))
        history.apply(open("stays", host: "a-server-that-stays-visible.example.com", at: Self.start))
        history.hide(connectionIDs: ["hidden"])
        var shared = history.shared
        // A text held already comes back in the storage it is held in; one that is not comes back as given.
        let given = String(repeating: "a", count: 1) + secret.dropFirst()
        #expect(Self.address(of: shared.string(given)) == Self.address(of: given))
        for index in 0..<(UserTrafficHistory.rowsGoneBeforeSharingAnew + 8) {
            history.apply(open("old-\(index)", host: "server-number-\(index).example.com", at: Self.start + 1))
        }
        history.apply(.advance(to: Self.start + history.configuration.connectionRetentionSeconds + 60))
        #expect(history.connectionCount == 0 && history.shared.rowsGone == 0, "the shared values were built anew")
    }

    @Test("hiding a row does not build the shared values anew, and leaves the names of other rows shared")
    func hidingARowLeavesTheRestShared() throws {
        var history = try history()
        let host = "a-server-with-a-long-name.example.com"
        for id in ["hidden", "stays"] { history.apply(open(id, host: host, at: Self.start)) }
        // Building anew sets this to zero.
        history.shared.rowsGone = 1
        for index in 0..<20 {
            history.apply(open("own-\(index)", host: "server-number-\(index).example.com", at: Self.start + 1))
            #expect(history.hide(connectionIDs: ["own-\(index)"]) == 1)
        }
        #expect(history.hide(connectionIDs: ["hidden"]) == 1)
        #expect(history.shared.rowsGone == 1)
        // The name counts for the row that stays, so a new row takes it from there.
        history.apply(open("next", host: String(repeating: "a", count: 1) + host.dropFirst(), at: Self.start + 2))
        let (stays, next) = (try #require(history.connections["stays"]?.host), try #require(history.connections["next"]?.host))
        #expect(Self.address(of: next) == Self.address(of: stays))
    }

    private static func address(of text: String) -> UnsafeRawPointer? {
        var text = text
        return text.withUTF8 { UnsafeRawPointer($0.baseAddress) }
    }
}
