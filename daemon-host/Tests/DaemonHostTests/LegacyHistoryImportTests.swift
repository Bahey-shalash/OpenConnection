import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing
import TrafficStats

@testable import DaemonHost

/// The one-time import of the retired history archive (history-store-design.md, section 4, plan step 8), with the archive the retired
/// store wrote (`traffic-stats/Tests/Golden/ConnectionHistory/history-rich.enc`, key 32 bytes of 0x01) in a fault-injecting file system and
/// the statistics store in a real folder.
struct LegacyHistoryImportTests {
    private let scratch = ScratchFolder("oc-legacy-import")
    private let historyKey = SymmetricKey(data: Data(repeating: 0x01, count: 32))
    private let trafficKey = SymmetricKey(data: Data(repeating: 0x09, count: 32))
    private let archiveURL = URL(fileURLWithPath: "/var/oc/history.enc")
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private let alpha = "/Applications/Alpha.app/Contents/MacOS/Alpha"

    private var rich: Data {
        get throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("traffic-stats/Tests/Golden/ConnectionHistory/history-rich.enc")
            return try Data(contentsOf: url)
        }
    }

    private func hub(_ folder: URL) throws -> TrafficStatsHub {
        try TrafficStatsHub(
            directory: folder.appendingPathComponent("traffic"), key: trafficKey, durable: false, clock: ManualClock(now: origin.addingTimeInterval(3_800)))
    }

    private func files(with archive: Data?) -> InMemoryFileSystem {
        let fileSystem = InMemoryFileSystem()
        if let archive { fileSystem.seed(archiveURL, archive) }
        return fileSystem
    }

    private func run(_ fileSystem: InMemoryFileSystem, into hub: TrafficStatsHub, key: SymmetricKey? = nil) async -> LegacyHistoryImport.Outcome {
        await LegacyHistoryImport(url: archiveURL, key: key ?? historyKey, fileSystem: fileSystem).run(into: hub)
    }

    /// Rows the one store recorded itself before the upgrade: the closed flow and the flow the old store had hidden, both of user 501.
    private func seed(_ hub: TrafficStatsHub) async {
        for (id, offset) in [("closed", 0.0), ("secret", 10)] {
            let flow = Flow(
                id: id, process: ProcessIdentity(path: alpha), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.1",
                remotePort: 443, verifiedHostnames: ["\(id).example.org"], timestamp: origin.addingTimeInterval(offset))
            let decision = ServiceDecision(flowID: id, action: .allow, ruleID: "rule-501", reason: "rule", hideFromMonitor: false)
            hub.decisionMade(DecisionEvent(flow: flow, decision: decision, source: .policy, at: origin.addingTimeInterval(offset)))
        }
        await hub.drain()
    }

    @Test("rules one to three apply and the archive is deleted once the import is durable")
    func rulesOneToThreeApplyAndTheArchiveIsDeletedOnceTheImportIsDurable() async throws {
        let folder = try scratch.privateDirectory()
        let hub = try hub(folder)
        await seed(hub)
        let fileSystem = files(with: try rich)
        let outcome = await run(fileSystem, into: hub)
        #expect(outcome == .imported(LegacyImportReport(completed: 1, added: 3, refused: 0, hidden: 1)))
        #expect(!fileSystem.exists(archiveURL), "deleted once the import is durable")
        let alphaHistory = try await hub.historySnapshot(userID: 501)
        #expect(alphaHistory.connections.map(\.descriptor.flowID) == ["closed", "idle", "blocked"], "rule 1, rule 2, and rule 3 hid secret")
        let closed = try #require(alphaHistory.connections.first)
        #expect(closed.descriptor.processInstanceID == "audit-token:501-closed", "rule 1: the archive's detail")
        #expect(closed.latest?.sequence == 2)
        #expect(closed.latest?.cumulative == TrafficCounter(), "rule 1 touches no counter: the store counted the same traffic")
        let beta = try await hub.historySnapshot(userID: 502)
        #expect(beta.connections.map(\.descriptor.flowID) == ["beta"])
        #expect(beta.totalTraffic == TrafficCounter(sent: 7, received: 8), "rule 2: its bytes")
        // Durable: a store opened afresh holds the same.
        let reopened = try self.hub(folder)
        let again = try await reopened.historySnapshot(userID: 501)
        #expect(again.connections.map(\.descriptor.flowID) == ["closed", "idle", "blocked"])
    }

    @Test("running the import twice changes nothing")
    func runningTheImportTwiceChangesNothing() async throws {
        let folder = try scratch.privateDirectory()
        let hub = try hub(folder)
        await seed(hub)
        let archive = try rich
        _ = await run(files(with: archive), into: hub)
        let once = try await hub.historySnapshot(userID: 501)
        let outcome = await run(files(with: archive), into: hub)
        #expect(outcome == .imported(LegacyImportReport()))
        let twice = try await hub.historySnapshot(userID: 501)
        #expect(twice == once)
    }

    @Test("a crash between the compaction and the delete imports again harmlessly")
    func crashBetweenTheCompactionAndTheDeleteImportsAgainHarmlessly() async throws {
        let folder = try scratch.privateDirectory()
        let hub = try hub(folder)
        let fileSystem = files(with: try rich)
        fileSystem.failNext(.remove, at: archiveURL)
        let first = await run(fileSystem, into: hub)
        #expect(first == .importedNotDeleted(LegacyImportReport(added: 4)))
        #expect(fileSystem.exists(archiveURL))
        // The next start: a new store on the same files imports again, which adds nothing, and deletes the archive.
        let restarted = try self.hub(folder)
        let second = await run(fileSystem, into: restarted)
        #expect(second == .imported(LegacyImportReport()))
        #expect(!fileSystem.exists(archiveURL))
        let snapshot = try await restarted.historySnapshot(userID: 501)
        #expect(snapshot.connections.count == 3, "each flow once")
        #expect(snapshot.totalTraffic == TrafficCounter(sent: 31, received: 902))
    }

    @Test("a crash between the import and the compaction leaves the archive")
    func crashBetweenTheImportAndTheCompactionLeavesTheArchive() async throws {
        let folder = try scratch.privateDirectory()
        let hub = try hub(folder)
        let traffic = folder.appendingPathComponent("traffic")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: traffic.path) }
        // The compaction cannot write its snapshot: the import is in memory only when the process ends.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: traffic.path)
        let fileSystem = files(with: try rich)
        let outcome = await run(fileSystem, into: hub)
        #expect(outcome == .failed)
        #expect(fileSystem.exists(archiveURL))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: traffic.path)
        let restarted = try self.hub(folder)
        let before = try await restarted.historySnapshot(userID: 501)
        #expect(before.connections.isEmpty, "nothing of the import reached the disk")
        let retried = await run(fileSystem, into: restarted)
        #expect(retried == .imported(LegacyImportReport(added: 4)))
        #expect(!fileSystem.exists(archiveURL))
    }

    @Test("an archive that cannot be read is left in place")
    func archiveThatCannotBeReadIsLeftInPlace() async throws {
        let folder = try scratch.privateDirectory()
        let hub = try hub(folder)
        let damaged = Data("not an archive".utf8)
        let broken = files(with: damaged)
        let unreadable = await run(broken, into: hub)
        #expect(unreadable == .unreadable("damaged"))
        #expect(try broken.read(archiveURL) == damaged, "untouched")
        let other = files(with: try rich)
        let wrongKey = await run(other, into: hub, key: SymmetricKey(data: Data(repeating: 0x02, count: 32)))
        #expect(wrongKey == .unreadable("wrong key or damaged"))
        #expect(other.exists(archiveURL))
        let none = await run(files(with: nil), into: hub)
        #expect(none == .nothingToImport)
    }

    /// The downgrade case seen from this build: a store it cannot read (here a per-user version it does not know, as version 4 is to
    /// the build before it) makes the statistics unavailable, touches no file, and the archive waits for a usable store.
    @Test("a store this build cannot read is left untouched and the archive waits")
    func storeThisBuildCannotReadIsLeftUntouchedAndTheArchiveWaits() async throws {
        let folder = try scratch.privateDirectory()
        let first = try hub(folder)
        await seed(first)
        _ = await run(files(with: try rich), into: first)
        let traffic = folder.appendingPathComponent("traffic")
        try Self.markSnapshotAsUnknownVersion(traffic.appendingPathComponent("traffic.snapshot"), key: trafficKey)
        let names = try FileManager.default.contentsOfDirectory(atPath: traffic.path).sorted()
        let before = try names.map { try Data(contentsOf: traffic.appendingPathComponent($0)) }
        let newer = try hub(folder)
        guard case .unavailable = await newer.integrity else {
            Issue.record("a store this build cannot read is unavailable")
            return
        }
        let status = await newer.status()
        #expect(status.state == .unavailable)
        let fileSystem = files(with: try rich)
        let outcome = await run(fileSystem, into: newer)
        #expect(outcome == .storeUnavailable)
        #expect(fileSystem.exists(archiveURL))
        #expect(try FileManager.default.contentsOfDirectory(atPath: traffic.path).sorted() == names)
        #expect(try names.map { try Data(contentsOf: traffic.appendingPathComponent($0)) } == before, "no file was touched")
    }

    /// Rewrites the first user's per-user snapshot version to 5 and seals the snapshot again: `OCTSNP01`, the sequence, then the box
    /// with both as authenticated data; inside, the container version, the salt, the user count, the user ID and that user's bytes.
    private static func markSnapshotAsUnknownVersion(_ url: URL, key: SymmetricKey) throws {
        let file = try Data(contentsOf: url)
        let head = file.prefix(16)
        let box = try AES.GCM.SealedBox(combined: file.dropFirst(16))
        var plain = [UInt8](try AES.GCM.open(box, using: key, authenticating: head))
        var position = 1
        func varint() -> UInt64 {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                let byte = plain[position]
                position += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
        }
        position += Int(varint())  // the salt
        _ = varint()  // users
        _ = varint()  // the first user's ID
        _ = varint()  // the length of its bytes
        #expect(plain[position] == 4, "a version 4 partition")
        plain[position] = 5
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: head)
        try (head + #require(sealed.combined)).write(to: url)
    }
}
