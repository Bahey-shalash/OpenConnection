import CryptoKit
import XCTest

@testable import TrafficStats

/// invariants.md D03 for the one history store, moved from the retired archive's tests: under the widest umask every file the store
/// writes is owner-only from the start, its folder is 0700, and nothing else is left in the folder.
final class StoreFileModeTests: XCTestCase {
    func testTheStoresFilesArePrivateEvenUnderAnOpenUmask() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("traffic-mode-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let previous = umask(0)
        defer { umask(previous) }
        let store = try PersistentTrafficHistory(directory: directory, key: TrafficStoreFixture.key, durable: false, clock: { 1_800_000_100 })
        try await store.ingest([.open(at: 1_800_000_000, connectionID: "c", codeIdentity: "/bin/app", host: "a.example", outcome: .allowed, userID: 501)])
        try await store.compact()
        try await store.ingest([.data(at: 1_800_000_001, connectionID: "c", bytesIn: 1, bytesOut: 1, userID: 501)])
        func mode(_ url: URL) throws -> Int { (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
        XCTAssertEqual(try mode(directory), 0o700)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(names, ["traffic.generation", "traffic.log", "traffic.snapshot"])
        for name in names { XCTAssertEqual(try mode(directory.appendingPathComponent(name)), 0o600, name) }
    }
}
