import Clocks
import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// BUG-UPD-05: the unpacker cannot hang on a full standard-error pipe, cannot run forever, and cannot fill the disk. It runs child
/// processes (`/bin/sh`, the real `ditto`) and waits on the system clock: the timeout test is a real wait of half a second.
@Suite(.tags(.integration))
struct DittoUnarchiverIntegrationTests {
    private let scratch = ScratchFolder("updater-ditto")
    private let root: URL
    private let out: URL

    init() throws {
        root = try scratch.directory()
        out = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    }

    private func runShell(_ script: String, timeout: TimeInterval = 20, maximumBytes: Int64 = 1 << 30) throws {
        try DittoUnarchiver.run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "sh", out.path], watching: out, timeout: timeout, maximumBytes: maximumBytes,
            fileSystem: LiveFileSystem(), clock: SystemClock())
    }

    private func runDitto(_ arguments: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = arguments
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    @Test("ditto unpacks a zip")
    func dittoUnpacksZip() throws {
        let src = try scratch.directory()
        Fixture.makeApp(in: src, version: "2.0", build: 20)
        let zip = src.appendingPathComponent("a.zip")
        #expect(try runDitto(["-c", "-k", "--keepParent", src.appendingPathComponent("OpenConnection.app").path, zip.path]) == 0)
        let unpacked = try scratch.directory()
        try DittoUnarchiver(fileSystem: LiveFileSystem(), clock: SystemClock()).unpack(archive: zip, into: unpacked)
        #expect(try BundleInfo.read(from: BundleFinder.findApp(in: unpacked, fileSystem: LiveFileSystem())).build == 20)
    }

    @Test("ditto rejects garbage")
    func dittoRejectsGarbage() throws {
        let f = root.appendingPathComponent("bad.zip")
        try Data("not a zip".utf8).write(to: f)
        #expect(throws: (any Error).self) { try DittoUnarchiver(fileSystem: LiveFileSystem(), clock: SystemClock()).unpack(archive: f, into: root) }
    }

    /// Pins BUG-UPD-05: a program that writes 300,000 bytes to standard error (more than a pipe holds) and fails is reported with its exit
    /// status and the start of its message. The old code read standard error only after the program exited, so this never returned.
    @Test("a large standard error does not block")
    func largeStandardErrorDoesNotBlock() throws {
        let error = #expect(throws: UpdateError.self) { try runShell("head -c 300000 /dev/zero | tr '\\0' x >&2; exit 3") }
        guard case .unarchiveFailed(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("exit 3"), "\(reason)")
        #expect(reason.utf8.count < 8192, "the message is capped")
    }

    /// Pins BUG-UPD-05: a program that never ends is stopped at the timeout.
    @Test("the timeout stops the unpacker")
    func timeoutStopsTheUnpacker() throws {
        let started = Date()
        let error = #expect(throws: UpdateError.self) { try runShell("exec sleep 30", timeout: 0.5) }
        guard case .unarchiveFailed(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("did not finish"), "\(reason)")
        #expect(Date().timeIntervalSince(started) < 10)
    }

    /// Pins BUG-UPD-05: output that grows past the cap while the program runs stops it.
    @Test("the unpacked size is capped while running")
    func unpackedSizeIsCappedWhileRunning() throws {
        let error = #expect(throws: UpdateError.self) {
            try runShell("head -c 20000000 /dev/zero > \"$1/big\"; exec sleep 30", maximumBytes: 1_000_000)
        }
        guard case .unarchiveFailed(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("unpacks to more than"), "\(reason)")
    }

    /// Pins BUG-UPD-05 with the real ditto: a zip that expands far beyond its size is refused, however fast it unpacks.
    @Test("a real zip bomb is refused")
    func realDittoZipBombIsRefused() throws {
        let src = root.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try Data(count: 20_000_000).write(to: src.appendingPathComponent("zeros.bin"))
        let zip = root.appendingPathComponent("bomb.zip")
        #expect(try runDitto(["-c", "-k", src.path, zip.path]) == 0)
        #expect(try Data(contentsOf: zip).count < 1_000_000, "the archive itself is small")
        let capped = DittoUnarchiver(maximumUnpackedBytes: 5_000_000, fileSystem: LiveFileSystem(), clock: SystemClock())
        let error = #expect(throws: UpdateError.self) { try capped.unpack(archive: zip, into: out) }
        guard case .unarchiveFailed(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("unpacks to more than"), "\(reason)")
        let standard = DittoUnarchiver(fileSystem: LiveFileSystem(), clock: SystemClock())
        #expect(throws: Never.self) { try standard.unpack(archive: zip, into: root.appendingPathComponent("out-default")) }
    }

    /// A folder that cannot be listed hides its files from the count, so the size is unknown and the download is refused.
    @Test("unpacked files that cannot be counted are refused")
    func unpackedFilesThatCannotBeCountedAreRefused() throws {
        defer { chmod(out.appendingPathComponent("hidden").path, 0o700) }
        let error = #expect(throws: UpdateError.self) {
            try runShell("mkdir \"$1/hidden\" && head -c 5000 /dev/zero > \"$1/hidden/big\" && chmod 0 \"$1/hidden\"", maximumBytes: 1000)
        }
        guard case .unarchiveFailed = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
    }
}
