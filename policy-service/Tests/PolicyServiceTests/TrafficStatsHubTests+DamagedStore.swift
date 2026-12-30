import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing
import TrafficStats
import TrafficStatsTestSupport

@testable import PolicyService

/// A store whose files are damaged records nothing for anybody. An erase starts it afresh; a store that only cannot be read now is left alone.
extension TrafficStatsHubTests {
    private var key: SymmetricKey { SymmetricKey(data: Data(repeating: 5, count: 32)) }

    private func hub(
        _ directory: URL, counter: InMemoryGenerationCounter, fileSystem: any FileSystem = LiveFileSystem()
    ) throws -> TrafficStatsHub {
        try TrafficStatsHub(
            directory: directory, key: key, durable: false, clock: ManualClock(now: origin), fileSystem: fileSystem, generationProtection: .custom(counter))
    }

    private func write(_ text: String, over name: String, in directory: URL) throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent(name))
    }

    @Test("an erase starts a damaged store afresh, and it records on without a restart", arguments: ["traffic.snapshot", "traffic.log"])
    func anEraseStartsADamagedStoreAfresh(file: String) async throws {
        let directory = try scratch.privateDirectory()
        let counter = InMemoryGenerationCounter()
        let healthy = try hub(directory, counter: counter)
        decide(healthy, "old", address: "203.0.113.1", at: origin)
        await healthy.drain()
        let recorded = try #require(try counter.load())
        try write("not a store", over: file, in: directory)

        let damaged = try hub(directory, counter: counter)
        #expect(await damaged.integrity == .unavailable(damaged: true))
        _ = try await damaged.eraseHistory(EraseHistoryRequest())
        #expect(await damaged.integrity == .ok)
        decide(damaged, "new", address: "203.0.113.2", at: origin)
        #expect(try await damaged.connections(userID: 501, TrafficConnectionsQuery()).map(\.connectionID) == ["new"])
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(left == ["traffic.log", "traffic.snapshot"], "the erased history is not kept under another name")

        let restarted = try hub(directory, counter: counter)
        #expect(await restarted.integrity == .ok, "the new store is no rollback of the old one")
        #expect(try #require(try counter.load()) > recorded, "an older copy of the old store still is one")
        #expect(try await restarted.connections(userID: 501, TrafficConnectionsQuery()).map(\.connectionID) == ["new"])
    }

    @Test("a store that cannot be read right now is left alone, and an erase works once it can be")
    func aStoreThatCannotBeReadRightNowIsLeftAlone() async throws {
        let directory = try scratch.privateDirectory()
        let snapshot = directory.appendingPathComponent("traffic.snapshot")
        let counter = InMemoryGenerationCounter()
        let healthy = try hub(directory, counter: counter)
        decide(healthy, "old", address: "203.0.113.1", at: origin)
        await healthy.drain()
        #expect(chmod(snapshot.path, 0) == 0)

        let closed = try hub(directory, counter: counter)
        #expect(await closed.integrity == .unavailable(damaged: false))
        await #expect(throws: ServiceError.statisticsUnavailable(rollback: false), "a store that may be fine was erased") {
            _ = try await closed.eraseHistory(EraseHistoryRequest())
        }
        await #expect(throws: ServiceError.statisticsUnavailable(rollback: false), "an unusable store answered") {
            _ = try await closed.destinations(viewer: 501, includeOtherUsers: false, TrafficDestinationsQuery())
        }
        #expect(chmod(snapshot.path, 0o600) == 0)
        #expect(try await closed.eraseHistory(EraseHistoryRequest()).connections == 1, "the history was still there to erase")
    }

    @Test("a disk without room for the new store leaves the damaged files as they are")
    func aFullDiskLeavesTheDamagedFilesAsTheyAre() async throws {
        let directory = URL(fileURLWithPath: "/traffic")
        let snapshot = directory.appendingPathComponent("traffic.snapshot")
        let files = InMemoryFileSystem()
        files.seed(snapshot, Data(repeating: 1, count: 100))
        let damaged = try hub(directory, counter: InMemoryGenerationCounter(), fileSystem: files)
        files.failNext(.replace, at: snapshot, with: .io("no space left", code: ENOSPC))
        await #expect(throws: ServiceError.storageFailure) { _ = try await damaged.eraseHistory(EraseHistoryRequest()) }
        #expect(await damaged.integrity == .unavailable(damaged: true), "the erase can be tried again")
        #expect(try files.read(snapshot) == Data(repeating: 1, count: 100))
    }
}
