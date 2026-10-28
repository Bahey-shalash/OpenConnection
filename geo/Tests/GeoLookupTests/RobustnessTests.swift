import XCTest
@testable import GeoLookup

final class RobustnessTests: GeoTestCase {
    func testWrongInputsAreRejected() throws {
        XCTAssertThrowsError(try GeoDatabase(data: Data()))
        XCTAssertThrowsError(try GeoDatabase(data: Data(repeating: 0, count: 500)))
        var data = try Fixture.build(Fixture.small).0
        data[8] = 9  // version
        XCTAssertThrowsError(try GeoDatabase(data: data)) { XCTAssertEqual($0 as? GeoError, .unsupportedVersion(9)) }
        let good = try Fixture.build(Fixture.small).0
        XCTAssertThrowsError(try GeoDatabase(data: good.prefix(good.count - 1)))
        XCTAssertThrowsError(try GeoDatabase(data: good.prefix(300)))
    }
    func testChecksumDetectsAnyFlippedByte() throws {
        let good = try Fixture.build(Fixture.small).0
        for position in stride(from: 0, to: good.count, by: 7) {
            var copy = good
            copy[position] ^= 0x55
            XCTAssertThrowsError(try GeoDatabase(data: copy), "byte \(position)")
        }
    }
    func testCorruptedFilesNeverCrashLookups() throws {
        let good = try Fixture.build(Fixture.synthetic(count: 300)).0
        var generator = SystemRandomNumberGenerator()
        var opened = 0
        for round in 0..<600 {
            var copy = good
            for _ in 0..<(1 + round % 4) { copy[Int.random(in: 0..<copy.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            guard let db = try? GeoDatabase(data: copy, verifyChecksum: false) else { continue }
            opened += 1
            for address in ["8.8.8.8", "1.0.0.1", "16.0.0.5", "2001:db8::1", "255.255.255.255", "::", "17.0.1.0", "2001:0:0:5::"] { _ = db.lookup(address) }
            for key in stride(from: UInt32(16_777_216), to: 17_000_000, by: 4099) { _ = db.lookup(ipv4: key) }
            _ = try? db.validateDeeply()
        }
        XCTAssertGreaterThan(opened, 50, "the fuzz must reach the lookup code")
    }
    func testDeepValidationCatchesDamageThatTheChecksumWasToldToIgnore() throws {
        let good = try Fixture.build(Fixture.synthetic(count: 200)).0
        var caught = 0
        for position in stride(from: GeoFormat.headerSize + 100, to: good.count - 40, by: 997) {
            var copy = good
            copy[position] ^= 0xFF
            if let db = try? GeoDatabase(data: copy, verifyChecksum: false), (try? db.validateDeeply()) == nil { caught += 1 }
        }
        XCTAssertGreaterThan(caught, 0)
    }
}
