import FileSystemPort
import Foundation
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The destination log writes through the file-system port, so each failure path can be made to happen: a write that tears, a rename that is refused.
extension DestinationLogTests {
    private func logConnection(_ id: String) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: "/usr/bin/curl", host: "api.example.com", remoteAddress: "203.0.113.4", outcome: .allowed,
            firstSeen: Date(timeIntervalSince1970: 100), sent: 1, received: 2)
    }

    @Test("the log is written owner-only and a torn write leaves the old file")
    func logIsWrittenOwnerOnlyAndATornWriteLeavesTheOldFile() throws {
        let fs = InMemoryFileSystem()
        let folder = URL(fileURLWithPath: "/state")
        let url = folder.appendingPathComponent("destinations.csv")
        let log = DestinationLog(fileURL: url, clock: ManualClock(), fileSystem: fs)
        log.merge([logConnection("a")])
        log.saveIfNeeded()
        #expect(log.lastError == nil)
        #expect(try fs.attributes(url).mode == 0o600)
        #expect(try fs.attributes(folder).mode == 0o700)
        #expect(fs.exists(folder.appendingPathComponent("destinations.state.json")))
        let before = try fs.read(url)
        log.merge([logConnection("b")])
        fs.tearNextReplace()
        log.saveIfNeeded()
        #expect(log.lastError?.hasPrefix("destinations.csv could not be saved. ") == true, "\(log.lastError ?? "")")
        #expect(try fs.read(url) == before, "the old file is intact")
        log.saveIfNeeded()
        #expect(log.lastError == nil, "the next save writes it")
        #expect(try fs.read(url) != before)
    }
}
