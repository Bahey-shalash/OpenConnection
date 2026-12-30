import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

struct GzipStreamDecoderTests {
    let scratch = ScratchFolder("geo-gzip")

    private func decode(_ gz: Data, chunk: Int) throws -> Data {
        let decoder = GzipStreamDecoder()
        var out = Data()
        var index = 0
        while index < gz.count {
            let end = min(gz.count, index + chunk)
            try gz.subdata(in: index..<end).withUnsafeBytes { try decoder.process($0) { out.append(contentsOf: $0) } }
            index = end
        }
        try decoder.finish()
        return out
    }

    @Test("the archive decodes the same whatever the chunking")
    func roundTripWithAwkwardChunking() throws {
        let text = String((0..<30_000).map { _ in "abcdefghij,\(Int.random(in: 0...9999))\n" }.joined())
        let gz = try Fixture.gzip(text)
        for chunk in [1, 5, 11, 4096, gz.count] { #expect(try decode(gz, chunk: chunk) == Data(text.utf8), "chunk \(chunk)") }
    }

    /// Only the download had a limit, and a small archive can unpack to a thousand times its size.
    @Test("an archive that unpacks to more than the limit is refused, and one of exactly the limit is not")
    func outputLimit() throws {
        let gz = try Fixture.gzip(String(repeating: "a", count: 3_000_000))
        func decoded(limit: UInt64) throws -> Int {
            let decoder = GzipStreamDecoder(maximumOutputBytes: limit)
            var count = 0
            try gz.withUnsafeBytes { try decoder.process($0) { count += $0.count } }
            try decoder.finish()
            return count
        }
        #expect(try decoded(limit: 3_000_000) == 3_000_000)
        #expect(throws: GeoError.invalidArchive("unpacks to more than 2999999 bytes")) { try decoded(limit: 2_999_999) }
    }

    @Test("an empty archive decodes to nothing")
    func emptyContent() throws {
        #expect(try decode(Fixture.gzip(""), chunk: 3) == Data())
    }

    @Test("text that is not gzip, a truncated stream and a corrupted stream are refused")
    func notGzipAndTruncationAndCorruption() throws {
        #expect(throws: (any Error).self) { try decode(Data("hello world, not gzip".utf8), chunk: 100) }
        let gz = try Fixture.gzip(String(repeating: "line of text\n", count: 5000))
        #expect(throws: GeoError.invalidArchive("truncated gzip stream")) { try decode(gz.prefix(gz.count - 3), chunk: 100) }
        var badCRC = gz
        badCRC[badCRC.count - 8] ^= 1
        #expect(throws: GeoError.invalidArchive("CRC-32 mismatch")) { try decode(badCRC, chunk: 100) }
        var badSize = gz
        badSize[badSize.count - 1] ^= 1
        #expect(throws: (any Error).self) { try decode(badSize, chunk: 100) }
        #expect(throws: (any Error).self) { try decode(gz + Data([1, 2, 3]), chunk: 100) }
        var damaged = gz
        damaged[gz.count / 2] ^= 0xFF
        #expect(throws: (any Error).self) { try decode(damaged, chunk: 100) }
    }
}
