import CryptoKit
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The record of program builds: what is an update, what is kept, and that it forgets.
struct ProgramBuildLogTests {
    private let files = InMemoryFileSystem()
    private let directory = URL(fileURLWithPath: "/traffic")
    private let key = SymmetricKey(data: Data(repeating: 4, count: 32))
    private var url: URL { directory.appendingPathComponent("programs.builds") }

    private func log(_ key: SymmetricKey? = nil) throws -> ProgramBuildLog {
        try files.createDirectory(directory, mode: 0o700)
        return ProgramBuildLog(directory: directory, key: key ?? self.key, fileSystem: files)
    }

    @Test("another build is an update, the first one and a return to a known one are not")
    func whatAnUpdateIs() throws {
        let log = try log()
        #expect(log.note(program: "/a", codeHash: Data([1]), at: 10))
        #expect(!log.note(program: "/a", codeHash: Data([1]), at: 11), "nothing new")
        #expect(log.updates(of: "/a").isEmpty)
        #expect(log.note(program: "/a", codeHash: Data([2]), at: 20))
        #expect(!log.note(program: "/a", codeHash: Data([1]), at: 30))
        #expect(!log.note(program: "/a", codeHash: Data([2]), at: 40))
        #expect(log.updates(of: "/a") == [ProgramBuild(codeHash: Data([2]), firstSeen: 20)])
    }

    @Test("new builds are written once, when the first of them is old enough")
    func newBuildsAreWrittenOnce() throws {
        let log = try log()
        log.note(program: "/a", codeHash: Data([1]), at: 10)
        log.note(program: "/b", codeHash: Data([1]), at: 60)
        try log.saveBuildsNoted(upTo: 9)
        #expect(!files.exists(url))
        try log.saveBuildsNoted(upTo: 10)
        #expect(files.exists(url))
        try files.remove(url)
        try log.saveBuildsNoted(upTo: 1_000)
        #expect(!files.exists(url), "nothing new since")
    }

    @Test("a write that fails is tried again a while later")
    func aFailedWriteIsTriedAgain() throws {
        let log = try log()
        log.note(program: "/a", codeHash: Data([1]), at: 10)
        files.failNext(.replace, at: url)
        #expect(throws: (any Error).self) { try log.saveBuildsNoted(upTo: 100) }
        try log.saveBuildsNoted(upTo: 100)
        #expect(!files.exists(url), "not at once, or a full disk would be written to without a pause")
        try log.saveBuildsNoted(upTo: 1_000)
        #expect(files.exists(url))
        #expect(log.unsavedSince == nil)
    }

    @Test("the record survives a restart, sealed, and a file that cannot be read starts it anew")
    func theRecordSurvivesARestart() throws {
        let first = try log()
        _ = first.note(program: "/Applications/Named.app", codeHash: Data([1]), at: 10)
        _ = first.note(program: "/Applications/Named.app", codeHash: Data([2]), at: 20)
        try first.save()
        let stored = try files.read(url)
        #expect(stored.range(of: Data("Named".utf8)) == nil)
        let second = try log()
        #expect(!second.foundDamage)
        #expect(second.updates(of: "/Applications/Named.app").map(\.firstSeen) == [20])
        let other = try log(SymmetricKey(data: Data(repeating: 9, count: 32)))
        #expect(other.foundDamage)
        #expect(other.updates(of: "/Applications/Named.app").isEmpty)
        #expect(other.note(program: "/b", codeHash: Data([1]), at: 30))
    }

    @Test("it stays small: the latest builds, and the programs changed last")
    func itStaysSmall() throws {
        let log = try log()
        for build in 0..<20 { _ = log.note(program: "/dev", codeHash: Data([UInt8(build)]), at: Int64(build)) }
        #expect(log.updates(of: "/dev").map(\.firstSeen) == Array(13..<20))
        for number in 0..<ProgramBuildLog.maximumPrograms {
            _ = log.note(program: "/p\(number)", codeHash: Data([1]), at: Int64(100 + number))
            _ = log.note(program: "/p\(number)", codeHash: Data([2]), at: Int64(100 + number))
        }
        #expect(log.updates(of: "/dev").isEmpty, "changed longest ago")
        #expect(log.updates(of: "/p\(ProgramBuildLog.maximumPrograms - 1)").count == 1)
        try log.save()
        #expect(try files.read(url).count < 400_000)
    }

    @Test("nothing is noted while recording is off, and an erase leaves neither memory nor file")
    func itForgets() throws {
        let log = try log()
        log.setRecording(false)
        #expect(!log.note(program: "/a", codeHash: Data([1]), at: 10))
        log.setRecording(true)
        _ = log.note(program: "/a", codeHash: Data([1]), at: 10)
        _ = log.note(program: "/a", codeHash: Data([2]), at: 20)
        try log.save()
        try log.erase()
        #expect(log.updates(of: "/a").isEmpty)
        #expect(!files.exists(url))
    }
}
