import Testing

@testable import TrafficStats

/// Nothing reports while the Mac sleeps, so silence over that time says nothing about a connection.
extension TrafficHistoryTests {
    private var day: Int64 { 86_400 }
    private var hour: Int64 { 3_600 }

    private func makeReported() throws -> TrafficHistory {
        var configuration = HistoryConfiguration()
        configuration.longestSilence = hour
        return try make(configuration)
    }

    @Test("a connection that is still open after a week asleep keeps its row and its later bytes")
    func anOpenConnectionOutlivesALongSleep() throws {
        var h = try makeReported()
        h.apply(.event(openEv(base, "open")))
        h.apply(.event(dataEv(base, "open", 5, 5)))
        h.apply(.event(openEv(base, "closed")))
        h.apply(.event(.close(at: base, connectionID: "closed")))
        let woke = base + 7 * day
        h.apply(.event(openEv(woke, "other")))
        #expect(h.connections().map(\.connectionID).sorted() == ["open", "other"], "a closed row still goes after its three days")
        #expect(h.apply(.event(dataEv(woke + 60, "open", 1_000, 10))) == nil)
        #expect(h.counters(.all).bytesIn == 1_005)
        #expect(h.counters(.process, name: "team.app").bytesIn == 1_005)
        // It has been heard of since, so the first sweep after the hour keeps it too.
        h.apply(.advance(to: woke + hour))
        #expect(h.connections().map(\.connectionID).sorted() == ["open", "other"])
    }

    @Test("a connection still silent an hour after the sleep goes")
    func aConnectionSilentAfterTheSleepGoes() throws {
        var h = try makeReported()
        h.apply(.event(openEv(base, "gone")))
        let woke = base + 7 * day
        h.apply(.event(openEv(woke, "other")))
        h.apply(.advance(to: woke + hour))
        #expect(h.connections().map(\.connectionID) == ["other"])
        #expect(h.apply(.event(dataEv(woke + hour, "gone", 1, 1))) == .unknownConnection)
    }

    @Test("a hidden connection that goes on after a week asleep stays hidden, also when the service starts again")
    func aHiddenConnectionStaysHiddenAfterALongSleep() throws {
        var h = try makeReported()
        h.apply(.event(openEv(base, "secret", proc: "secret.app")))
        #expect(h.hide(connectionIDs: ["secret"]) == 1)
        let woke = base + 7 * day
        h.apply(.advance(to: woke))
        h = try TrafficHistory.decodeSnapshot(h.encodeSnapshot(), configuration: h.configuration)
        #expect(h.apply(.event(openEv(woke + 700, "secret", proc: "secret.app"))) == nil)
        #expect(h.apply(.event(dataEv(woke + 700, "secret", 1_000, 0))) == nil)
        #expect(h.connections().isEmpty)
        #expect(h.counters(.process, name: "secret.app") == Counters())
        #expect(h.counters(.hidden).bytesIn == 1_000)
        #expect(h.counters(.all).bytesIn == 1_000)
        h.apply(.advance(to: woke + 700))
        for hours in 1...73 { h.apply(.advance(to: woke + 700 + Int64(hours) * hour)) }
        #expect(h.hiddenCount == 0, "three days awake without a word still forget it")
    }
}
