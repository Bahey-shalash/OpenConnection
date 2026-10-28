import CryptoKit
import XCTest

@testable import TrafficStats

/// Golden `traffic.generation` file. The reader requires exactly 48 bytes; the comment in `Generation.swift` that says 56 is wrong.
final class FileGenerationCounterGoldenTests: XCTestCase {
    private let key = TrafficStoreFixture.key

    override func setUp() async throws {
        try await TrafficStoreFixture.recordIfRequested()
    }

    private func counter(at url: URL) -> FileGenerationCounter { FileGenerationCounter(url: url, key: key, durable: false) }

    private func scratchFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("octgen-\(UUID().uuidString)")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Pins invariants.md D39: the committed file is 48 bytes (magic, u64 little-endian generation, 32-byte HMAC) and loads as generation 4.
    func testCommittedFileLayoutAndLoad() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.generation")
        XCTAssertEqual(data.count, 48)
        XCTAssertEqual(Array(data.prefix(8)), Array("OCTGEN01".utf8))
        XCTAssertEqual(Array(data[8..<16]), [4, 0, 0, 0, 0, 0, 0, 0], "the generation is the journal sequence")
        let macKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Data("openconnection.traffic.generation".utf8), outputByteCount: 32)
        let expected = Data(HMAC<SHA256>.authenticationCode(for: data.prefix(16), using: SymmetricKey(data: macKey.withUnsafeBytes { Data($0) })))
        XCTAssertEqual(data.suffix(32), expected)
        XCTAssertEqual(try counter(at: try scratchFile(data)).load(), 4)
    }

    /// Pins invariants.md D39: storing generation 4 with the fixed key reproduces the committed file byte for byte.
    func testStoringReproducesTheCommittedBytes() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.generation")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("octgen-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try counter(at: url).store(4)
        XCTAssertEqual(try Data(contentsOf: url), data)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    /// Pins invariants.md D39: only exactly 48 bytes are accepted, so a 56-byte file (the size the stale comment names) is corrupt.
    func testOnly48BytesAreAccepted() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.generation")
        for variant in [data + Data(repeating: 0, count: 8), Data(data.dropLast()), Data()] {
            let url = try scratchFile(variant)
            XCTAssertThrowsError(try counter(at: url).load()) { XCTAssertEqual($0 as? TrafficStatsError, .corrupt("generation counter")) }
        }
    }

    /// Pins invariants.md D39: a flipped generation byte or the wrong store key fails authentication.
    func testWrongKeyAndEditedGenerationAreRejected() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.generation")
        var edited = data
        edited[8] = 3
        XCTAssertThrowsError(try counter(at: try scratchFile(edited)).load()) {
            XCTAssertEqual($0 as? TrafficStatsError, .corrupt("generation counter authentication"))
        }
        let other = FileGenerationCounter(url: try scratchFile(data), key: SymmetricKey(data: Data(repeating: 2, count: 32)), durable: false)
        XCTAssertThrowsError(try other.load())
    }

    /// Pins invariants.md D39: a store whose counter is ahead of the recovered journal refuses to open (rollback-detected).
    func testCounterAheadOfTheCommittedStoreRefusesToOpen() async throws {
        let dir = try TrafficStoreFixture.copyOfGoldenStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileGenerationCounter(url: dir.appendingPathComponent("traffic.generation"), key: key, durable: false).store(5)
        do {
            _ = try PersistentTrafficHistory(directory: dir, key: key, durable: false, clock: TrafficStoreFixture.clock)
            XCTFail("expected rollbackDetected")
        } catch {
            XCTAssertEqual(error as? TrafficStatsError, .rollbackDetected(recorded: 5, found: 4))
        }
    }
}
