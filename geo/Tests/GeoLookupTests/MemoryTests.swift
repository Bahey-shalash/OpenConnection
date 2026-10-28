import XCTest
import Foundation
@testable import GeoLookup

/// The database is read in place from the mapped file; opening and verifying it must not put a copy on the heap.
final class MemoryTests: GeoTestCase {
    func testTheDatabaseReadsTheCallersBytesInPlace() throws {
        let file = try Fixture.temporaryDirectory().appendingPathComponent("a.ocgeo")
        try Fixture.build(Fixture.synthetic(count: 2_000)).0.write(to: file)
        let mapped = try Data(contentsOf: file, options: .alwaysMapped)
        let database = try GeoDatabase(data: mapped, verifyChecksum: false)
        let same = mapped.withUnsafeBytes { a in database.data.withUnsafeBytes { b in a.baseAddress == b.baseAddress && a.count == b.count } }
        XCTAssertTrue(same, "a copy of the file (50 MB for the real database) would sit on the heap for as long as the daemon runs")
        // And through the file API.
        let opened = try GeoDatabase(contentsOf: file)
        XCTAssertEqual(opened.lookup("16.0.0.5"), database.lookup("16.0.0.5"))
        XCTAssertEqual(opened.byteCount, mapped.count)
    }

    func testFileChecksumIsStillVerifiedAndFailsOnADamagedFile() throws {
        let dir = try Fixture.temporaryDirectory()
        let good = try Fixture.build(Fixture.synthetic(count: 500)).0
        let file = dir.appendingPathComponent("a.ocgeo")
        try good.write(to: file)
        XCTAssertNoThrow(try GeoDatabase(contentsOf: file))
        var damaged = good
        damaged[good.count / 2] ^= 0x40
        let bad = dir.appendingPathComponent("b.ocgeo")
        try damaged.write(to: bad)
        XCTAssertThrowsError(try GeoDatabase(contentsOf: bad)) { XCTAssertEqual($0 as? GeoError, .checksumMismatch) }
        XCTAssertNoThrow(try GeoDatabase(contentsOf: bad, verifyChecksum: false), "structure is fine, only the hash is wrong")
        // A slice (indices not starting at zero) is still accepted and answers the same.
        let framed = Data(repeating: 0, count: 5) + good
        let slice = framed.suffix(from: 5)
        XCTAssertEqual(try GeoDatabase(data: slice).lookup("16.0.0.5"), try GeoDatabase(data: good).lookup("16.0.0.5"))
    }

    func testStoreSkipsTheWholeFileHashOnlyWhenTheInstallRecordVouchesForTheFile() throws {
        let dir = try Fixture.temporaryDirectory()
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"))
        let good = try Fixture.build(Fixture.small).0
        let staged = store.stagingURL()
        try good.write(to: staged)
        let content = try GeoDatabase(data: good).contentSHA256
        let record = GeoInstallRecord(
            datasetMonth: "2026-10", sourceURL: "u", sourceSHA256: "s", fileSHA256: content, installedAt: Date(), ipv4Ranges: 1, ipv6Ranges: 1)
        try store.install(staged: staged, record: record)
        XCTAssertNotNil(store.openCurrent())
        // Damage inside a section, trailer untouched: vouched by the record, so it opens (lookups are bounds-checked anyway).
        var damaged = good
        damaged[good.count / 2] ^= 0x01
        try damaged.write(to: store.currentURL)
        XCTAssertNotNil(store.openCurrent(), "the recorded hash equals the file's trailer, so the 50 MB read is skipped")
        // Without a record for the file, the full hash runs and refuses it.
        try store.updateState { $0.installed = nil }
        XCTAssertNil(store.openCurrent())
        // A trailer that differs from the record is refused as well.
        try store.updateState {
            $0.installed = GeoInstallRecord(
                datasetMonth: "2026-10", sourceURL: "u", sourceSHA256: "s", fileSHA256: "other", installedAt: Date(), ipv4Ranges: 1, ipv6Ranges: 1)
        }
        XCTAssertNil(store.openCurrent())
    }

    func testStreamedBuildEqualsTheInMemoryBuild() throws {
        let csv = Fixture.synthetic(count: 3_000)
        let builder = { () throws -> GeoDatabaseBuilder in
            let b = GeoDatabaseBuilder(metadata: Fixture.metadata())
            try b.append(Data(csv.utf8))
            return b
        }
        let inMemory = try builder().finish()
        let target = try Fixture.temporaryDirectory().appendingPathComponent("out.ocgeo")
        let metadata = try builder().finish(writingTo: target)
        XCTAssertEqual(try Data(contentsOf: target), inMemory.file)
        XCTAssertEqual(metadata, inMemory.metadata)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path), ["out.ocgeo"], "no temporary file is left behind")
        XCTAssertNoThrow(try GeoDatabase(contentsOf: target).validateDeeply())
    }
}
