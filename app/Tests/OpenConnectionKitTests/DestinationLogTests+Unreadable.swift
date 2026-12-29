import FileSystemPort
import Foundation
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// BUG-MDL-08: a destinations.csv that did not start with the expected header was read as empty and then overwritten.
extension DestinationLogTests {
    private func keptCopies(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent.hasPrefix("destinations.csv.unreadable-")
        }
    }
    private func unreadableConnection(_ id: String) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: "/usr/bin/curl", host: "api.example.com", remoteAddress: "203.0.113.4", outcome: .allowed,
            firstSeen: Date(timeIntervalSince1970: 100), sent: 1, received: 2)
    }

    @Test("a CSV with another header is kept and the user is told")
    func csvWithAnotherHeaderIsKeptAndTheUserIsTold() throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("destinations.csv")
        let original = Data("program;server;count\ncurl;api.example.com;3\n".utf8)
        try original.write(to: file)
        let log = DestinationLog(fileURL: file)
        #expect(log.records.isEmpty)
        #expect(log.lastError != nil)
        let kept = try keptCopies(in: folder)
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: kept[0]) == original)
        // New connections are recorded to a fresh file; the kept copy is not touched, and the notice survives the save.
        log.merge([unreadableConnection("a")])
        log.saveIfNeeded()
        #expect(try Data(contentsOf: kept[0]) == original)
        #expect(DestinationLog.parse(try String(contentsOf: file, encoding: .utf8)).count == 1)
        #expect(log.lastError != nil)
    }

    @Test("a file that cannot be read as text is kept")
    func fileThatCannotBeReadAsTextIsKept() throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("destinations.csv")
        let original = Data([0xff, 0xfe, 0x00, 0x80, 0xc0])
        try original.write(to: file)
        let log = DestinationLog(fileURL: file)
        #expect(log.lastError != nil)
        #expect(try keptCopies(in: folder).map { try Data(contentsOf: $0) } == [original])
    }

    @Test("a missing file is a first run and a readable one loads")
    func missingFileIsAFirstRunAndAReadableOneLoads() throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("destinations.csv")
        let first = DestinationLog(fileURL: file)
        #expect(first.lastError == nil)
        #expect(first.records.isEmpty)
        first.merge([unreadableConnection("a")])
        first.saveIfNeeded()
        let second = DestinationLog(fileURL: file)
        #expect(second.records.count == 1)
        #expect(second.lastError == nil)
        #expect(try keptCopies(in: folder).count == 0)
    }

    /// The file is moved aside on the clock's time through the file-system port, and a move that fails blocks saving over it.
    @Test("an unreadable log is moved aside on the clock's time and a failed move blocks saving")
    func unreadableLogIsMovedAsideOnTheClocksTimeAndAFailedMoveBlocksSaving() throws {
        let folder = URL(fileURLWithPath: "/state")
        let fs = InMemoryFileSystem()
        let url = folder.appendingPathComponent("destinations.csv")
        fs.seed(url, Data("not a destination file\n".utf8))
        let log = DestinationLog(fileURL: url, clock: ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000)), fileSystem: fs)
        #expect(log.lastError?.contains("destinations.csv.unreadable-20270115T080000Z") == true, "\(log.lastError ?? "")")
        #expect(!fs.exists(url))
        #expect(fs.exists(folder.appendingPathComponent("destinations.csv.unreadable-20270115T080000Z")))

        let stuck = InMemoryFileSystem()
        stuck.seed(url, Data("not a destination file\n".utf8))
        stuck.failNext(.move)
        let blocked = DestinationLog(fileURL: url, clock: ManualClock(), fileSystem: stuck)
        #expect(blocked.lastError?.contains("could not be read or moved aside") == true, "\(blocked.lastError ?? "")")
        blocked.merge([unreadableConnection("a")])
        blocked.saveIfNeeded()
        #expect(try stuck.read(url) == Data("not a destination file\n".utf8), "the file that could not be read is not overwritten")
    }

    /// The state file is only bookkeeping: losing it must not stop the log, and must not go unsaid.
    @Test("an unreadable state file is kept aside and reported, and the places stay", arguments: [true, false])
    func anUnreadableStateFileIsKeptAsideAndReported(canMove: Bool) throws {
        let folder = URL(fileURLWithPath: "/state")
        let fs = InMemoryFileSystem()
        let url = folder.appendingPathComponent("destinations.csv")
        let state = folder.appendingPathComponent("destinations.state.json")
        let first = DestinationLog(fileURL: url, clock: ManualClock(), fileSystem: fs)
        first.merge([unreadableConnection("a")])
        first.saveIfNeeded()
        fs.seed(state, Data("half a fi".utf8))
        if !canMove { fs.failNext(.move) }
        let second = DestinationLog(fileURL: url, clock: ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000)), fileSystem: fs)
        #expect(second.records.count == 1)
        #expect(second.lastError?.contains("may be counted twice") == true, "\(second.lastError ?? "")")
        #expect(fs.exists(folder.appendingPathComponent("destinations.state.json.unreadable-20270115T080000Z")) == canMove)
        second.merge([unreadableConnection("b")])
        second.saveIfNeeded()
        #expect(second.lastError?.contains("may be counted twice") == true, "a later save does not hide it")
        #expect(DestinationLog(fileURL: url, clock: ManualClock(), fileSystem: fs).lastError == nil, "the next run reads the new state file")
    }
}
