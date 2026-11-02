import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

struct GeoDatabaseBuilderTests {
    let scratch = ScratchFolder("geo-builder")

    @Test("the chunk size of the input does not change the file", arguments: [1, 3, 17, 64])
    func chunkSizeDoesNotChangeTheFile(chunk: Int) throws {
        let whole = try Fixture.build(Fixture.small, chunk: 1 << 20).0
        #expect(try Fixture.build(Fixture.small, chunk: chunk).0 == whole)
    }

    @Test("CRLF line ends, blank lines and a missing final newline are accepted")
    func crlfAndBlankLinesAndMissingFinalNewline() throws {
        let csv = "1.0.0.0,1.0.0.255,OC,AU,Queensland,Brisbane,-27.4767,153.017\r\n\r\n2.0.0.0,2.0.0.255,EU,FR,,Paris,48.85,2.35"
        let db = try Fixture.database(csv)
        #expect(db.lookup("2.0.0.9")?.city == "Paris")
        #expect(db.lookup("1.0.0.9")?.city == "Brisbane")
    }

    @Test(
        "bad input is refused",
        arguments: [
            "",
            "1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2,extra\n",
            "1.0.0.0,1.0.0.255,OC,AU\n",
            "x,1.0.0.255,OC,AU,Q,C,1,2\n",
            "1.0.0.0,1.0.0.255,oc,au,Q,C,1,2\n",
            "1.0.0.0,1.0.0.255,OC,AU,Q,C,95,2\n",
            "1.0.0.0,1.0.0.255,OC,AU,Q,C,1,181\n",
            "1.0.0.0,1.0.0.255,OC,AU,Q,C,abc,2\n",
            "1.0.0.0,1.0.0.255,OC,AU,\"Q,C,1,2\n",
            "1.0.0.255,1.0.0.0,OC,AU,Q,C,1,2\n",
            "2.0.0.0,2.0.0.255,OC,AU,Q,C,1,2\n1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n",
            "1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n1.0.0.128,1.0.1.255,OC,AU,Q,C,1,2\n",
            "1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n",
            "::,::ff,OC,AU,Q,C,1,2\n1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n",  // IPv4 after IPv6
            // BUG-GEO-01: the second IPv6 range starts inside the first one (the shared last /64 is the only tolerance).
            "2001:db8::,2001:db8:0:ff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,1,2\n"
                + "2001:db8:0:80::,2001:db8:1:ffff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,1,2\n",
            "1.0.0.0,::1,OC,AU,Q,C,1,2\n",
            String(repeating: "a", count: 5000) + "\n"
        ])
    func badInputIsRefused(csv: String) {
        #expect(throws: (any Error).self) { try Fixture.build(csv) }
    }

    @Test("IPv6 ranges may share their boundary /64")
    func ipv6RangesMayShareTheirBoundarySlash64() throws {
        let csv =
            "2001:db8::,2001:db8:0:5:7fff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,1,2\n"
            + "2001:db8:0:5:8000::,2001:db8:0:ffff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Bonn,1,2\n"
        #expect(throws: Never.self) { try Fixture.build(csv) }
    }

    @Test(
        "a coordinate is read as millionths of a degree within its limit, or refused",
        arguments: [
            ("-27.4767", Int32(90), Int32?.some(-27_476_700)), ("7.16595", 90, 7_165_950), ("0", 90, 0),
            ("89.9999999", 90, 90_000_000),  // rounds up to the limit
            ("12.3456789", 90, 12_345_679), ("90", 90, 90_000_000), ("90.000001", 90, nil), ("", 90, nil), ("-", 90, nil), ("1e5", 90, nil),
            ("1.2.3", 90, nil), (".", 90, nil), ("-179.5", 180, -179_500_000)
        ])
    func coordinateParsing(text: String, limit: Int32, expected: Int32?) {
        #expect(GeoDatabaseBuilder.parseCoordinate(Array(text.utf8)[...], limit: limit) == expected)
    }

    @Test("long strings are truncated on character boundaries")
    func longStringsAreTruncatedOnCharacterBoundaries() throws {
        let city = String(repeating: "é", count: 200)  // 400 bytes
        let db = try Fixture.database("1.0.0.0,1.0.0.255,EU,FR,,\(city),1,2\n")
        let got = try #require(db.lookup("1.0.0.1")?.city)
        #expect(got.utf8.count <= 255)
        #expect(got.allSatisfy { $0 == "é" })
        #expect(got.count > 100)
    }

    @Test("a streamed build writes the same file as the in-memory build")
    func streamedBuildEqualsTheInMemoryBuild() throws {
        let csv = Fixture.synthetic(count: 3_000)
        let builder = { () throws -> GeoDatabaseBuilder in
            let b = GeoDatabaseBuilder(metadata: Fixture.metadata())
            try b.append(Data(csv.utf8))
            return b
        }
        let inMemory = try builder().finish()
        let target = try scratch.directory().appendingPathComponent("out.ocgeo")
        let metadata = try builder().finish(writingTo: target)
        #expect(try Data(contentsOf: target) == inMemory.file)
        #expect(metadata == inMemory.metadata)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["out.ocgeo"], "no temporary file is left behind")
        #expect(throws: Never.self) { try GeoDatabase(contentsOf: target).validateDeeply() }
    }

    /// Both outputs are the same bytes: the in-memory file and the streamed one, which is how the updater writes.
    @Test("the streamed file has the bytes of the in-memory file and its SHA-256 trailer")
    func theStreamedFileIsTheInMemoryFile() throws {
        let metadata = Fixture.metadata()
        let builder = GeoDatabaseBuilder(metadata: metadata)
        try builder.append(Data(Fixture.small.utf8))
        let memory = try builder.finish()
        let again = GeoDatabaseBuilder(metadata: metadata)
        try again.append(Data(Fixture.small.utf8))
        let url = try scratch.directory().appendingPathComponent("w.ocgeo")
        let meta = try again.finish(writingTo: url)
        #expect(try Data(contentsOf: url) == memory.file)
        #expect(meta == memory.metadata)
        #expect(memory.file.suffix(GeoFormat.trailerSize) == Data(SHA256.hash(data: memory.file.dropLast(GeoFormat.trailerSize))))
    }
}
