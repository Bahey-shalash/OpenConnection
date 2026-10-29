import XCTest
import Clocks
import FileSystemPort
@testable import OpenConnectionUpdater

/// BUG-UPD-05: the unpacker cannot hang on a full standard-error pipe, cannot run forever, and cannot fill the disk.
final class UnarchiveLimitsTests: XCTestCase {
    var root: URL!
    var out: URL!

    override func setUp() {
        root = Fixture.tempDir()
        out = root.appendingPathComponent("out")
        try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func runShell(_ script: String, timeout: TimeInterval = 20, maximumBytes: Int64 = 1 << 30) throws {
        try DittoUnarchiver.run(
            URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "sh", out.path], watching: out, timeout: timeout, maximumBytes: maximumBytes,
            fileSystem: LiveFileSystem(), clock: SystemClock())
    }

    /// Pins BUG-UPD-05: a program that writes 300,000 bytes to standard error (more than a pipe holds) and fails is reported with its exit
    /// status and the start of its message. The old code read standard error only after the program exited, so this never returned.
    func testLargeStandardErrorDoesNotBlock() {
        XCTAssertThrowsError(try runShell("head -c 300000 /dev/zero | tr '\\0' x >&2; exit 3")) { error in
            guard case UpdateError.unarchiveFailed(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("exit 3"), reason)
            XCTAssertLessThan(reason.utf8.count, 8192, "the message is capped")
        }
    }

    /// Pins BUG-UPD-05: a program that never ends is stopped at the timeout.
    func testTimeoutStopsTheUnpacker() {
        let started = Date()
        XCTAssertThrowsError(try runShell("exec sleep 30", timeout: 0.5)) { error in
            guard case UpdateError.unarchiveFailed(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("did not finish"), reason)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    /// Pins BUG-UPD-05: output that grows past the cap while the program runs stops it.
    func testUnpackedSizeIsCappedWhileRunning() {
        XCTAssertThrowsError(try runShell("head -c 20000000 /dev/zero > \"$1/big\"; exec sleep 30", maximumBytes: 1_000_000)) { error in
            guard case UpdateError.unarchiveFailed(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("unpacks to more than"), reason)
        }
    }

    /// Pins BUG-UPD-05 with the real ditto: a zip that expands far beyond its size is refused, however fast it unpacks.
    func testRealDittoZipBombIsRefused() throws {
        let src = root.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try Data(count: 20_000_000).write(to: src.appendingPathComponent("zeros.bin"))
        let zip = root.appendingPathComponent("bomb.zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", src.path, zip.path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertLessThan(try Data(contentsOf: zip).count, 1_000_000, "the archive itself is small")
        let capped = DittoUnarchiver(maximumUnpackedBytes: 5_000_000, fileSystem: LiveFileSystem(), clock: SystemClock())
        XCTAssertThrowsError(try capped.unpack(archive: zip, into: out)) { error in
            guard case UpdateError.unarchiveFailed(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("unpacks to more than"), reason)
        }
        let standard = DittoUnarchiver(fileSystem: LiveFileSystem(), clock: SystemClock())
        XCTAssertNoThrow(try standard.unpack(archive: zip, into: root.appendingPathComponent("out-default")))
    }
}
