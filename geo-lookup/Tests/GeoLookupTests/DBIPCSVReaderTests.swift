import Foundation
import Testing

@testable import GeoLookup

/// The CSV reader alone: framing, fields and numbers, with no tables and no database.
struct DBIPCSVReaderTests {
    private func rows(_ chunks: [String], finish: Bool = true) throws -> [DBIPRow] {
        var reader = DBIPCSVReader()
        var found: [DBIPRow] = []
        for chunk in chunks {
            try Array(chunk.utf8).withUnsafeBytes { try reader.append($0) { found.append($0) } }
        }
        if finish { try reader.finish { found.append($0) } }
        return found
    }

    @Test("rows keep their fields whatever the chunking and line ending")
    func rowsKeepTheirFieldsWhateverTheChunkingAndLineEnding() throws {
        let line = "1.0.0.0,1.0.0.255,OC,AU,Queensland,\"South \"\"Bris\"\", bane\",-27.4767,153.017"
        for chunks in [[line + "\r\n"], [String(line.prefix(10)), String(line.dropFirst(10)) + "\n"], [line]] {
            let found = try rows(chunks)
            #expect(found.count == 1)
            let row = try #require(found.first)
            #expect(row.line == 1)
            #expect(String(decoding: row.country, as: UTF8.self) == "AU")
            #expect(String(decoding: row.city, as: UTF8.self) == "South \"Bris\", bane")
            #expect(row.coordinates?.latitude == -27_476_700)
            #expect(row.coordinates?.longitude == 153_017_000)
            guard case .v4(let start) = row.start, case .v4(let end) = row.end else {
                Issue.record("IPv4 row")
                return
            }
            #expect(start == 0x0100_0000)
            #expect(end == 0x0100_00FF)
        }
    }

    @Test("a partial last line waits for finish and empty lines count but yield nothing")
    func aPartialLastLineWaitsForFinishAndEmptyLinesCountButYieldNothing() throws {
        var reader = DBIPCSVReader()
        var count = 0
        try Array("\n8.8.8.0,8.8.8.255,NA,US,,,0,0".utf8).withUnsafeBytes { try reader.append($0) { _ in count += 1 } }
        #expect(count == 0)
        #expect(reader.lineCount == 1)
        try reader.finish { _ in count += 1 }
        #expect(count == 1)
        #expect(reader.lineCount == 2)
    }

    @Test("a bad coordinate is reported as nil and the row still parses")
    func aBadCoordinateIsReportedAsNilAndTheRowStillParses() throws {
        let row = try #require(rows(["8.8.8.0,8.8.8.255,NA,US,,,95,0\n"]).first)
        #expect(row.coordinates == nil)
    }

    @Test("malformed lines name their line")
    func malformedLinesNameTheirLine() {
        func message(_ text: String) -> String? {
            do {
                _ = try rows([text])
                return nil
            } catch GeoError.invalidInput(let message) { return message } catch { return "\(error)" }
        }
        #expect(message("1.0.0.0,1.0.0.255,OC,AU\n") == "line 1: expected 8 fields")
        #expect(message("x,1.0.0.255,OC,AU,,,0,0\n") == "line 1: bad address")
        #expect(message("\n1.0.0.0,1.0.0.255,OC,\"AU,,,0,0\n") == "line 2: unterminated quote")
        #expect(message(String(repeating: "a", count: 5_000)) == "line 1 is too long")
    }
}
