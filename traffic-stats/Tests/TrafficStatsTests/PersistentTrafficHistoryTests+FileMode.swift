import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

extension PersistentTrafficHistoryTests {
    /// invariants.md D03 for the one history store, moved from the retired archive's tests: under the widest umask every file the store
    /// writes is owner-only from the start, its folder is 0700, and nothing else is left in the folder.
    ///
    /// The process `umask` is global, so the suite is `.serialized` and restores it in `defer`. Tests of other suites that run at the
    /// same time only create their own scratch files, whose modes none of them reads.
    @Suite(.serialized)
    struct FileModeTests {
        let scratch = ScratchFolder("traffic-mode")
        @Test("the store's files are private even under an open umask")
        func storeFilesArePrivateEvenUnderAnOpenUmask() async throws {
            let directory = try scratch.storeDirectory()
            let previous = umask(0)
            defer { umask(previous) }
            let store = try PersistentTrafficHistory(directory: directory, key: TrafficStoreFixture.key, durable: false, clock: { 1_800_000_100 })
            try await store.ingest([.open(at: 1_800_000_000, connectionID: "c", codeIdentity: "/bin/app", host: "a.example", outcome: .allowed, userID: 501)])
            try await store.compact()
            try await store.ingest([.data(at: 1_800_000_001, connectionID: "c", bytesIn: 1, bytesOut: 1, userID: 501)])
            func mode(_ url: URL) throws -> Int { (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
            #expect(try mode(directory) == 0o700)
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            #expect(names == ["traffic.generation", "traffic.log", "traffic.snapshot"])
            for name in names { #expect(try mode(directory.appendingPathComponent(name)) == 0o600, "\(name)") }
        }
    }
}
