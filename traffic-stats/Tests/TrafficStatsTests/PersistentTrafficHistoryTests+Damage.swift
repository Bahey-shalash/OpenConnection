import CryptoKit
import FileSystemPort
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing
import TrafficStatsTestSupport

@testable import TrafficStats

/// What must never reach the files because it could not be read back, and starting afresh when they are damaged all the same.
extension PersistentTrafficHistoryTests {
    private func open(_ directory: URL, _ protection: GenerationProtection = .directoryFile) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: directory, key: TrafficStoreFixture.key, durable: false, generationProtection: protection, clock: TrafficStoreFixture.clock)
    }

    private func startAfresh(_ directory: URL, _ protection: GenerationProtection = .directoryFile) throws {
        try PersistentTrafficHistory.startAfresh(
            directory: directory, key: TrafficStoreFixture.key, configuration: HistoryConfiguration(), durable: false, generationProtection: protection)
    }

    private static let long = String(repeating: "x", count: ByteReader.maxString + 1)

    /// One operation per text field that is one byte longer than the decoder reads.
    private static let unreadable: [String: HistoryOperation] = {
        func event(_ change: (inout TrafficEvent) -> Void) -> HistoryOperation {
            var event = TrafficEvent.open(at: 1_800_000_000, connectionID: "bad", codeIdentity: "app", outcome: .allowed)
            change(&event)
            return .event(event)
        }
        func detail(_ change: (inout ConnectionDetail) -> Void) -> HistoryOperation {
            var detail = ConnectionDetail(processInstanceID: "p", startedAt: 1_800_000_000)
            change(&detail)
            return event { $0.detail = detail }
        }
        return [
            "connection ID": event { $0.connectionID = long }, "program": event { $0.codeIdentity = long }, "host": event { $0.host = long },
            "domain": event { $0.domain = long }, "address": event { $0.remoteAddress = long }, "rule of an event": event { $0.ruleID = long },
            "helper": event { $0.via = long }, "process instance": detail { $0.processInstanceID = long },
            "asserted name": detail { $0.assertedHostname = long }, "verified name": detail { $0.verifiedHostnames = [long] },
            "too many verified names": detail { $0.verifiedHostnames = Array(repeating: "a", count: ConnectionDetail.maxVerifiedHostnames + 1) },
            "rule match": .ruleMatch(ruleID: long, at: 1_800_000_000),
            "report": .report(connectionID: long, state: ReportState(disposition: .allowed, sequence: 1, reportedAt: 1_800_000_000))
        ]
    }()

    @Test("an operation that could not be read back is refused and never journaled", arguments: unreadable.keys.sorted())
    func anOperationThatCouldNotBeReadBackIsNeverJournaled(field: String) async throws {
        let directory = try scratch.storeDirectory()
        let store = try open(directory)
        let refused = try #require(Self.unreadable[field])
        let good = HistoryOperation.event(openEv(TrafficStoreFixture.t0, "good"))
        #expect(try await store.record([refused, good]) == [.invalid, nil], "\(field)")
        #expect(try await store.record([refused]) == [.invalid])
        let reopened = try open(directory)
        #expect(await reopened.history.connections().map(\.connectionID) == ["good"])
    }

    @Test("the calls for one rule match and one report refuse an overlong text too")
    func theSingleCallsRefuseAnOverlongTextToo() async throws {
        let directory = try scratch.storeDirectory()
        let store = try open(directory)
        try await store.recordRuleMatch(ruleID: Self.long, at: TrafficStoreFixture.t0)
        let state = ReportState(disposition: .allowed, sequence: 1, reportedAt: TrafficStoreFixture.t0)
        #expect(try await store.recordReport(connectionID: Self.long, state: state) == .invalid)
        #expect(try await store.ingest([openEv(TrafficStoreFixture.t0, Self.long)]).rejected == [.invalid: 1])
        #expect(await (try open(directory)).recovery.replayedRecords == 0)
    }

    /// U+0130 has two bytes, and three in lower case.
    @Test("a domain that grows in lower case does not spoil the snapshot")
    func aDomainThatGrowsInLowerCaseDoesNotSpoilTheSnapshot() async throws {
        let directory = try scratch.storeDirectory()
        let store = try open(directory)
        var event = openEv(TrafficStoreFixture.t0, "c")
        event.domain = String(repeating: "\u{130}", count: ByteReader.maxString / 2)
        try await store.ingest([event])
        try await store.compact()
        #expect(try await open(directory).history.connections().map(\.connectionID) == ["c"])
    }

    @Test("a damaged counter is replaced with the store, and one that cannot be read now stops the start")
    func aDamagedCounterIsReplacedWithTheStore() async throws {
        let directory = try scratch.storeDirectory()
        _ = try open(directory)
        let counter = directory.appendingPathComponent("traffic.generation")
        try Data("damaged".utf8).write(to: counter)
        try startAfresh(directory)
        #expect(await (try open(directory)).generation == 1)

        let snapshot = directory.appendingPathComponent("traffic.snapshot")
        try Data("damaged".utf8).write(to: snapshot)
        #expect(throws: TrafficStatsError.io("locked")) { try startAfresh(directory, .custom(LockedCounter())) }
        #expect(try Data(contentsOf: snapshot) == Data("damaged".utf8), "nothing is replaced while the counter cannot be read")
    }

    /// A counter in a keychain that is still locked.
    private struct LockedCounter: GenerationCounterStore {
        func load() throws -> UInt64? { throw TrafficStatsError.io("locked") }
        func store(_ generation: UInt64) throws { throw TrafficStatsError.io("locked") }
    }
}
