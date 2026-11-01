import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

/// The database is read in place from the mapped file; opening and verifying it must not put a copy on the heap.
extension GeoDatabaseTests {
    @Test("the database reads the callers bytes in place")
    func theDatabaseReadsTheCallersBytesInPlace() throws {
        let file = try scratch.directory().appendingPathComponent("a.ocgeo")
        try Fixture.build(Fixture.synthetic(count: 2_000)).0.write(to: file)
        let mapped = try Data(contentsOf: file, options: .alwaysMapped)
        let database = try GeoDatabase(data: mapped, verifyChecksum: false)
        let same = mapped.withUnsafeBytes { a in database.data.withUnsafeBytes { b in a.baseAddress == b.baseAddress && a.count == b.count } }
        #expect(same, "a copy of the file (50 MB for the real database) would sit on the heap for as long as the daemon runs")
        // And through the file API.
        let opened = try GeoDatabase(contentsOf: file)
        #expect(opened.lookup("16.0.0.5") == database.lookup("16.0.0.5"))
        #expect(opened.byteCount == mapped.count)
    }

    @Test("file checksum is still verified and fails on a damaged file")
    func fileChecksumIsStillVerifiedAndFailsOnADamagedFile() throws {
        let dir = try scratch.directory()
        let good = try Fixture.build(Fixture.synthetic(count: 500)).0
        let file = dir.appendingPathComponent("a.ocgeo")
        try good.write(to: file)
        #expect(throws: Never.self) { try GeoDatabase(contentsOf: file) }
        var damaged = good
        damaged[good.count / 2] ^= 0x40
        let bad = dir.appendingPathComponent("b.ocgeo")
        try damaged.write(to: bad)
        #expect(throws: GeoError.checksumMismatch) { try GeoDatabase(contentsOf: bad) }
        #expect(throws: Never.self, "structure is fine, only the hash is wrong") { try GeoDatabase(contentsOf: bad, verifyChecksum: false) }
        // A slice (indices not starting at zero) is still accepted and answers the same.
        let framed = Data(repeating: 0, count: 5) + good
        let slice = framed.suffix(from: 5)
        #expect(try GeoDatabase(data: slice).lookup("16.0.0.5") == GeoDatabase(data: good).lookup("16.0.0.5"))
    }
}
