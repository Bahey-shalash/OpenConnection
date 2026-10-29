import XCTest

@testable import GeoLookup

/// The CSV reader alone: framing, fields and numbers, with no tables and no database.
final class DBIPCSVReaderTests: GeoTestCase {
    private func rows(_ chunks: [String], finish: Bool = true) throws -> [DBIPRow] {
        var reader = DBIPCSVReader()
        var found: [DBIPRow] = []
        for chunk in chunks {
            try Array(chunk.utf8).withUnsafeBytes { try reader.append($0) { found.append($0) } }
        }
        if finish { try reader.finish { found.append($0) } }
        return found
    }

    func testRowsKeepTheirFieldsWhateverTheChunkingAndLineEnding() throws {
        let line = "1.0.0.0,1.0.0.255,OC,AU,Queensland,\"South \"\"Bris\"\", bane\",-27.4767,153.017"
        for chunks in [[line + "\r\n"], [String(line.prefix(10)), String(line.dropFirst(10)) + "\n"], [line]] {
            let found = try rows(chunks)
            XCTAssertEqual(found.count, 1)
            let row = try XCTUnwrap(found.first)
            XCTAssertEqual(row.line, 1)
            XCTAssertEqual(String(decoding: row.country, as: UTF8.self), "AU")
            XCTAssertEqual(String(decoding: row.city, as: UTF8.self), "South \"Bris\", bane")
            XCTAssertEqual(row.coordinates?.latitude, -27_476_700)
            XCTAssertEqual(row.coordinates?.longitude, 153_017_000)
            guard case .v4(let start) = row.start, case .v4(let end) = row.end else { return XCTFail("IPv4 row") }
            XCTAssertEqual(start, 0x0100_0000)
            XCTAssertEqual(end, 0x0100_00FF)
        }
    }

    func testAPartialLastLineWaitsForFinishAndEmptyLinesCountButYieldNothing() throws {
        var reader = DBIPCSVReader()
        var count = 0
        try Array("\n8.8.8.0,8.8.8.255,NA,US,,,0,0".utf8).withUnsafeBytes { try reader.append($0) { _ in count += 1 } }
        XCTAssertEqual(count, 0)
        XCTAssertEqual(reader.lineCount, 1)
        try reader.finish { _ in count += 1 }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(reader.lineCount, 2)
    }

    func testABadCoordinateIsReportedAsNilAndTheRowStillParses() throws {
        let row = try XCTUnwrap(rows(["8.8.8.0,8.8.8.255,NA,US,,,95,0\n"]).first)
        XCTAssertNil(row.coordinates)
    }

    func testMalformedLinesNameTheirLine() {
        func message(_ text: String) -> String? {
            do {
                _ = try rows([text])
                return nil
            } catch GeoError.invalidInput(let message) { return message } catch { return "\(error)" }
        }
        XCTAssertEqual(message("1.0.0.0,1.0.0.255,OC,AU\n"), "line 1: expected 8 fields")
        XCTAssertEqual(message("x,1.0.0.255,OC,AU,,,0,0\n"), "line 1: bad address")
        XCTAssertEqual(message("\n1.0.0.0,1.0.0.255,OC,\"AU,,,0,0\n"), "line 2: unterminated quote")
        XCTAssertEqual(message(String(repeating: "a", count: 5_000)), "line 1 is too long")
    }
}
