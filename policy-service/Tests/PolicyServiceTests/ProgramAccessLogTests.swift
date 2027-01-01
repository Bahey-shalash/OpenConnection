import Foundation
import PolicyWire
import PortsTestSupport
import Synchronization
import Testing

@testable import PolicyService

/// The service's record of what programs other than the app did (`ProgramAccessLog`).
struct ProgramAccessLogTests {
    private let url = URL(fileURLWithPath: "/data/configuration.enc.access")
    private let clock = ManualClock()
    private let files = InMemoryFileSystem()
    private let terminal = ConfigurationActor(userID: 501, isAdministrator: true, origin: .terminal)

    private func log() -> ProgramAccessLog { ProgramAccessLog(url: url, clock: clock, fileSystem: files) }

    @Test("the same call within the hour is one line, another call its own")
    func repeatsAreCounted() throws {
        let log = log()
        log.note(.history, by: terminal, outcome: .refused)
        clock.advance(by: 10)
        log.note(.updateConfiguration, by: terminal, changes: ["upsertRule"], outcome: .done)
        clock.advance(by: 10)
        log.note(.history, by: terminal, outcome: .refused)
        #expect(log.entries.map(\.operation) == ["history", "updateConfiguration"], "latest first")
        #expect(log.entries.first?.count == 2)
        #expect(log.entries.first.map { $0.lastTime - $0.time } == 20)
        clock.advance(by: 3_600)
        log.note(.history, by: terminal, outcome: .refused)
        #expect(log.entries.count == 3, "an hour later it is a new line")
        log.note(.history, by: .internal, outcome: .done)
        #expect(log.entries.count == 3, "the service's own work is no program's")
    }

    @Test("a new line is written with the next tick, a count within a minute, and both are read again")
    func whatIsWrittenWhen() throws {
        try files.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
        let first = log()
        first.saveDue()
        #expect(!files.exists(url), "nothing to write")
        first.note(.history, by: terminal, outcome: .done)
        first.saveDue()
        #expect(try files.attributes(url).mode == 0o600)
        #expect(log().entries == first.entries)
        first.note(.history, by: terminal, outcome: .done)
        first.saveDue()
        #expect(log().entries.first?.count == 1, "a count waits")
        clock.advance(by: 60)
        first.saveDue()
        #expect(log().entries.first?.count == 2)
        first.note(.history, by: terminal, outcome: .done)
        first.saveAll()
        #expect(log().entries.first?.count == 3, "a stop writes everything")
    }

    @Test("the host is told when something has to be written, and until when it may wait")
    func theHostIsTold() throws {
        try files.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
        let told = Mutex(0)
        let log = ProgramAccessLog(url: url, clock: clock, fileSystem: files) { told.withLock { $0 += 1 } }
        #expect(log.secondsUntilDue == nil)
        log.note(.history, by: terminal, outcome: .done)
        #expect(log.secondsUntilDue == 0)
        #expect(told.withLock { $0 } == 1)
        log.saveDue()
        log.note(.history, by: terminal, outcome: .done)
        #expect(told.withLock { $0 } == 2)
        #expect(log.secondsUntilDue == 60)
        clock.advance(by: 25)
        log.note(.history, by: terminal, outcome: .done)
        #expect(told.withLock { $0 } == 2, "the save that is due writes this count too")
        #expect(log.secondsUntilDue == 35)
    }

    @Test("a count that waits is written with the next tick after the clock was set back, not when it has caught up")
    func aClockSetBack() throws {
        try files.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
        let log = log()
        log.note(.history, by: terminal, outcome: .done)
        log.saveDue()
        log.note(.history, by: terminal, outcome: .done)
        clock.setWallClock(to: clock.now().addingTimeInterval(-86_400))
        #expect(log.secondsUntilDue == 60)
        log.saveDue()
        #expect(self.log().entries.first?.count == 2)
        #expect(log.secondsUntilDue == nil, "nothing wakes the service any more")
    }

    @Test("the oldest lines leave a full record, and a damaged file begins anew")
    func theBounds() throws {
        let log = log()
        for user in 0..<UInt32(ProgramAccessLog.maximumEntries + 5) {
            log.note(.history, by: ConfigurationActor(userID: user, isAdministrator: false, origin: .terminal), outcome: .refused)
        }
        #expect(log.entries.count == ProgramAccessLog.maximumEntries)
        #expect(log.entries.map(\.userID).min() == 5)
        files.seed(url, Data("damaged".utf8))
        #expect(self.log().entries.isEmpty)
    }
}
