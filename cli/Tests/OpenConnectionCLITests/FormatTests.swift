import AgentClient
import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// Durations, dates, byte counts and tables as the commands print and read them.
struct FormatTests {
    @Test("duration and date parsing")
    func durationAndDateParsing() throws {
        #expect(try Format.parseDuration("10") == 600)
        #expect(try Format.parseDuration("2h") == 7200)
        #expect(try Format.parseDuration("1d") == 86400)
        #expect(try Format.parseDuration("30s") == 30)
        for bad in ["", "0m", "-5m", "abc", "1x", "1e99d"] { #expect(throws: (any Error).self, "\(bad)") { try Format.parseDuration(bad) } }
        let utc = TimeZone(identifier: "UTC")!
        #expect(try Format.parseDate("2026-10-27 14:03:11", zone: utc).timeIntervalSince1970 == 1_793_109_791)
        #expect(try Format.parseDate("2026-10-27", zone: utc).timeIntervalSince1970 == 1_793_059_200)
        #expect(throws: (any Error).self) { try Format.parseDate("27.10.2026", zone: utc) }
        #expect(throws: (any Error).self) { try Format.parseDate("2026-13-40 00:00:00", zone: utc) }
    }

    @Test("formatting")
    func formatting() {
        #expect(Format.bytes(0) == "0 B")
        #expect(Format.bytes(1536) == "1.5 KiB")
        #expect(Format.bytes(5 * 1024 * 1024) == "5.0 MiB")
        #expect(Format.table(["A", "BB"], [["xxx", "1"], ["y", "22"]]) == "A    BB\nxxx  1\ny    22")
    }
}

/// The history is handed over as raw data, so its refusal arrives as the service's own word.
struct RawRefusalTests {
    @Test("a refused history call reads like every other refusal")
    func rawRefusalIsExplained() {
        #expect(Format.describe(AgentClientError.remote("unauthorized")) == Format.describe(ServiceReplyError.unauthorized))
        #expect(Format.describe(AgentClientError.remote("History unavailable")) == "service error: History unavailable")
    }
}
