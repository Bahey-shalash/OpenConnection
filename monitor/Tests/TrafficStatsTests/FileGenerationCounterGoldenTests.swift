import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Golden `traffic.generation` file. The reader requires exactly 48 bytes; the comment in `Generation.swift` that says 56 is wrong.
struct FileGenerationCounterGoldenTests {
    let scratch = ScratchFolder("traffic-generation")
    private let key = TrafficStoreFixture.key

    init() async throws { try await GoldenRecording.shared.recordOnce() }
    private func counter(at url: URL) -> FileGenerationCounter { FileGenerationCounter(url: url, key: key, durable: false) }

    private func scratchFile(_ data: Data) throws -> URL {
        let url = try scratch.storeDirectory()
        try data.write(to: url)
        return url
    }

    /// Pins invariants.md D39: the committed file is 48 bytes (magic, u64 little-endian generation, 32-byte HMAC) and loads as generation 4.
    @Test("the committed counter file has its layout and loads as generation 4")
    func committedFileHasItsLayoutAndLoadsAsGeneration4() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.generation")
        #expect(data.count == 48)
        #expect(Array(data.prefix(8)) == Array("OCTGEN01".utf8))
        #expect(Array(data[8..<16]) == [4, 0, 0, 0, 0, 0, 0, 0], "the generation is the journal sequence")
        let macKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Data("openconnection.traffic.generation".utf8), outputByteCount: 32)
        let expected = Data(HMAC<SHA256>.authenticationCode(for: data.prefix(16), using: SymmetricKey(data: macKey.withUnsafeBytes { Data($0) })))
        #expect(data.suffix(32) == expected)
        #expect(try counter(at: try scratchFile(data)).load() == 4)
    }

    /// Pins invariants.md D39: storing generation 4 with the fixed key reproduces the committed file byte for byte.
    @Test("storing reproduces the committed bytes")
    func storingReproducesTheCommittedBytes() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.generation")
        let url = try scratch.storeDirectory()
        try counter(at: url).store(4)
        #expect(try Data(contentsOf: url) == data)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// Pins invariants.md D39: only exactly 48 bytes are accepted, so a 56-byte file (the size the stale comment names) is corrupt.
    @Test("only 48 bytes are accepted")
    func only48BytesAreAccepted() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.generation")
        for variant in [data + Data(repeating: 0, count: 8), Data(data.dropLast()), Data()] {
            let url = try scratchFile(variant)
            #expect(throws: TrafficStatsError.corrupt("generation counter")) { try counter(at: url).load() }
        }
    }

    /// Pins invariants.md D39: a flipped generation byte or the wrong store key fails authentication.
    @Test("wrong key and edited generation are rejected")
    func wrongKeyAndEditedGenerationAreRejected() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.generation")
        var edited = data
        edited[8] = 3
        #expect(throws: TrafficStatsError.corrupt("generation counter authentication")) { try counter(at: try scratchFile(edited)).load() }
        let other = FileGenerationCounter(url: try scratchFile(data), key: SymmetricKey(data: Data(repeating: 2, count: 32)), durable: false)
        #expect(throws: (any Error).self) { try other.load() }
    }

    /// Pins invariants.md D39: a store whose counter is ahead of the recovered journal refuses to open (rollback-detected).
    @Test("counter ahead of the committed store refuses to open")
    func counterAheadOfTheCommittedStoreRefusesToOpen() async throws {
        let dir = try TrafficStoreFixture.copyOfGoldenStore(at: scratch.storeDirectory())
        try FileGenerationCounter(url: dir.appendingPathComponent("traffic.generation"), key: key, durable: false).store(5)
        do {
            _ = try PersistentTrafficHistory(directory: dir, key: key, durable: false, clock: TrafficStoreFixture.clock)
            Issue.record("expected rollbackDetected")
        } catch {
            #expect((error as? TrafficStatsError) == .rollbackDetected(recorded: 5, found: 4))
        }
    }
}
