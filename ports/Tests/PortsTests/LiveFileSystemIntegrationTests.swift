import FileSystemPort
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

/// The real file system under a scratch folder. `.serialized` because one test changes the process-wide umask.
@Suite(.tags(.integration), .serialized)
struct LiveFileSystemIntegrationTests {
    private let scratch = ScratchFolder("ports-live")

    @Test("replace leaves no temporary file and applies the mode despite the umask")
    func replaceLeavesNoTemporaryFileAndAppliesTheMode() throws {
        let root = try scratch.directory()
        let fs = LiveFileSystem()
        let file = root.appendingPathComponent("state.json")
        let previous = umask(0o077)
        defer { umask(previous) }
        try fs.replace(file, with: Data("{}".utf8), mode: 0o644, durable: true)
        #expect(try fs.list(root).map(\.lastPathComponent) == ["state.json"])
        #expect(try fs.attributes(file).mode == 0o644)
    }

    @Test("a temporary file left by a crash is cleared by the next replace")
    func temporaryFileLeftByACrashIsCleared() throws {
        let root = try scratch.directory()
        let fs = LiveFileSystem()
        let file = root.appendingPathComponent("state.json")
        try Data("torn".utf8).write(to: root.appendingPathComponent(".state.json.tmp"))
        try fs.replace(file, with: Data("{}".utf8), mode: 0o600, durable: true)
        #expect(try fs.list(root).map(\.lastPathComponent) == ["state.json"])
        #expect(try fs.read(file) == Data("{}".utf8))
    }

    @Test("a missing file and an unreadable file are told apart")
    func missingAndUnreadableFilesAreToldApart() throws {
        let root = try scratch.directory()
        let fs = LiveFileSystem()
        let file = root.appendingPathComponent("locked")
        try fs.replace(file, with: Data([1]), mode: 0o000, durable: false)
        let missing = root.appendingPathComponent("missing")
        #expect(throws: FileSystemError.notFound(missing.path)) { try fs.read(missing) }
        if getuid() != 0 {
            #expect(throws: FileSystemError.permissionDenied(file.path)) { try fs.read(file) }
        }
    }

    @Test("it meets the file system contract")
    func meetsTheFileSystemContract() throws {
        let root = try scratch.directory()
        #expect(throws: Never.self) { try FileSystemContract.verify(LiveFileSystem(), root: root.resolvingSymlinksInPath()) }
    }
}
