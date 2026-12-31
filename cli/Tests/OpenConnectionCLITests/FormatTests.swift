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

    /// Where summer time starts at midnight that day has no 00:00, and it is still a day to ask about.
    @Test("a date alone is the start of that day, also on a day without a midnight")
    func aDateAloneIsTheStartOfTheDay() throws {
        for (day, zone) in [("2026-09-06", "America/Santiago"), ("2026-03-08", "America/Havana"), ("2026-03-29", "Asia/Beirut")] {
            let zone = try #require(TimeZone(identifier: zone))
            let start = try Format.parseDate(day, zone: zone)
            #expect(Format.timestamp(start, zone: zone) == "\(day) 01:00:00")
        }
        let zurich = try #require(TimeZone(identifier: "Europe/Zurich"))
        #expect(Format.timestamp(try Format.parseDate(" 2026-03-29 ", zone: zurich), zone: zurich) == "2026-03-29 00:00:00")
        #expect(throws: (any Error).self) { try Format.parseDate("2026-02-30", zone: zurich) }
    }

    /// Read as written, `26` is the year 26, and a listing since then is the whole history.
    @Test("a date needs its year in full")
    func aDateNeedsItsYearInFull() {
        for short in ["26-10-27", "26-10-27 14:03:11", "6-10-27", "926-10-27T00:00:00"] {
            #expect(throws: (any Error).self, "\(short)") { try Format.parseDate(short, zone: .gmt) }
        }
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

    @Test("a table keeps every cell whole and its columns in line, whatever letters it holds")
    func aTableKeepsAccentsAndPicturesWhole() {
        // An accent written as a letter and a mark (as some file names are), and a picture made of several code units.
        let names = ["cafe\u{301} rule", "\u{1F6E1}\u{FE0F} shield", "plain name"]
        let lines = Format.table(["NAME", "ON"], names.map { [$0, "yes"] }).split(separator: "\n").map(String.init)
        for (name, line) in zip(names, lines.dropFirst()) {
            #expect(line.hasPrefix(name) && line.hasSuffix("  yes"), "\(line.debugDescription)")
            #expect(line.count == name.count + String(repeating: " ", count: 10 - name.count).count + 5, "\(line.debugDescription)")
        }
    }
}
