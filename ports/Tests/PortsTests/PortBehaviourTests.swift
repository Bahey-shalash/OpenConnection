import FileSystemPort
import Foundation
import HTTPTransport
import PortsTestSupport
import XCTest

final class ResponsePolicyTests: XCTestCase {
    func testStatusTable() throws {
        let policy = ResponsePolicy()
        let rows: [(status: Int, conditional: Bool, expected: Result<ResponsePolicy.Verdict, ResponsePolicy.Rejection>)] = [
            (200, false, .success(.content)),
            (200, true, .success(.content)),
            (304, true, .success(.notModified)),
            (304, false, .failure(.unexpectedNotModified)),
            (204, false, .failure(.status(204))),
            (301, false, .failure(.status(301))),
            (404, true, .failure(.status(404))),
            (500, false, .failure(.status(500)))
        ]
        for row in rows {
            let actual = Result { () throws(ResponsePolicy.Rejection) in try policy.evaluate(status: row.status, headers: [:], conditional: row.conditional) }
            XCTAssertEqual(actual, row.expected, "status \(row.status), conditional \(row.conditional)")
        }
    }

    func testContentTypeTable() {
        let policy = ResponsePolicy(contentTypes: ["text/plain", "application/json"])
        let rows: [(header: String?, expected: Result<ResponsePolicy.Verdict, ResponsePolicy.Rejection>)] = [
            ("text/plain", .success(.content)),
            ("Text/Plain; charset=utf-8", .success(.content)),
            ("application/json", .success(.content)),
            ("text/html", .failure(.contentType("text/html"))),
            (nil, .failure(.contentType(nil))),
            ("", .failure(.contentType(nil)))
        ]
        for row in rows {
            let headers = row.header.map { ["Content-Type": $0] } ?? [:]
            let actual = Result { () throws(ResponsePolicy.Rejection) in try policy.evaluate(status: 200, headers: headers, conditional: false) }
            XCTAssertEqual(actual, row.expected, "header \(row.header ?? "none")")
        }
    }

    func testAnyContentTypeWithoutASet() throws {
        XCTAssertEqual(try ResponsePolicy().evaluate(status: 200, headers: [:], conditional: false), .content)
    }

    func testHostLimitsAreCaseInsensitiveAndRequireHTTPS() {
        let limits = TransportLimits.hosts(["Updates.Example.test"], maximumBodyBytes: 1)
        XCTAssertTrue(limits.permits(URL(string: "https://updates.example.test/feed")!))
        XCTAssertFalse(limits.permits(URL(string: "http://updates.example.test/feed")!))
        XCTAssertFalse(limits.permits(URL(string: "https://other.example.test/feed")!))
        XCTAssertTrue(TransportLimits.hosts([], maximumBodyBytes: 1).permits(URL(string: "https://any.example.test/")!))
    }
}

final class ManualClockTests: XCTestCase {
    func testSleepersWakeInDeadlineOrderOnlyWhenTheClockPassesThem() async throws {
        let clock = ManualClock()
        let start = clock.now()
        let order = Recorder()
        let late = Task {
            try await clock.sleep(until: start.addingTimeInterval(20))
            order.add("late")
        }
        let early = Task {
            try await clock.sleep(until: start.addingTimeInterval(10))
            order.add("early")
        }
        await clock.waitForSleepers(2)
        clock.advance(by: 9)
        XCTAssertEqual(clock.sleeperCount, 2)
        clock.advance(by: 1)
        try await early.value
        XCTAssertEqual(order.items, ["early"])
        clock.advance(by: 10)
        try await late.value
        XCTAssertEqual(order.items, ["early", "late"])
    }

    func testACancelledSleeperNeverStaysListed() async throws {
        let clock = ManualClock()
        // Cancelling at once races the sleeper being listed; whichever wins, the task ends and nothing stays behind.
        for _ in 0..<500 {
            let sleeper = Task { try await clock.sleep(until: clock.now().addingTimeInterval(3600)) }
            sleeper.cancel()
            do {
                try await sleeper.value
                XCTFail("a cancelled sleep returned normally")
            } catch { XCTAssertTrue(error is CancellationError) }
        }
        XCTAssertEqual(clock.sleeperCount, 0)
    }

    func testSettingTheWallClockWakesDueSleepersWithoutMovingUptime() async throws {
        let clock = ManualClock()
        let sleeper = Task { try await clock.sleep(until: clock.now().addingTimeInterval(3600)) }
        await clock.waitForSleepers()
        clock.setWallClock(to: clock.now().addingTimeInterval(7200))
        try await sleeper.value
        XCTAssertEqual(clock.uptime(), 0)
    }
}

final class ManualClockTimeoutTests: XCTestCase {
    func testAWallClockChangeNeitherShortensNorStretchesATimeout() async throws {
        let clock = ManualClock()
        let ended = Recorder()
        let timeout = Task {
            try await clock.sleep(for: 5)
            ended.add("timeout")
        }
        await clock.waitForSleepers()
        clock.setWallClock(to: clock.now().addingTimeInterval(3600))
        clock.setWallClock(to: clock.now().addingTimeInterval(-7200))
        XCTAssertEqual(clock.sleeperCount, 1, "a wall-clock step does not end an uptime sleep")
        clock.advance(by: 5)
        try await timeout.value
        XCTAssertEqual(ended.items, ["timeout"])
    }
}

final class InMemoryFileSystemFaultTests: XCTestCase {
    func testAnInjectedFaultFiresOnceOnTheNamedPath() throws {
        let fs = InMemoryFileSystem()
        let file = URL(fileURLWithPath: "/d/f")
        try fs.createDirectory(URL(fileURLWithPath: "/d"), mode: 0o700)
        fs.failNext(.replace, at: file, with: .permissionDenied("/d/f"))
        XCTAssertThrowsError(try fs.replace(file, with: Data([1]), mode: 0o600, durable: true)) {
            XCTAssertEqual($0 as? FileSystemError, .permissionDenied("/d/f"))
        }
        try fs.replace(file, with: Data([1]), mode: 0o600, durable: true)
        XCTAssertEqual(try fs.read(file), Data([1]))
    }

    func testATornReplaceLeavesTheOldBytes() throws {
        let fs = InMemoryFileSystem()
        let file = URL(fileURLWithPath: "/f")
        try fs.replace(file, with: Data([1]), mode: 0o600, durable: true)
        fs.tearNextReplace()
        XCTAssertThrowsError(try fs.replace(file, with: Data([2]), mode: 0o600, durable: true))
        XCTAssertEqual(try fs.read(file), Data([1]))
    }

    func testSeededAttributesAreReported() throws {
        let fs = InMemoryFileSystem()
        fs.seed(URL(fileURLWithPath: "/etc/x"), Data(), mode: 0o666, ownerID: 0)
        let attributes = try fs.attributes(URL(fileURLWithPath: "/etc/x"))
        XCTAssertEqual(attributes.mode, 0o666)
        XCTAssertEqual(attributes.ownerID, 0)
    }
}

final class ScriptedResponderTests: XCTestCase {
    func testSetReplacesWhatWasQueued() async throws {
        let transport = ScriptedHTTPTransport()
        let url = URL(string: "https://lists.example.test/feed")!
        let limits = TransportLimits(maximumBodyBytes: 100)
        transport.on(url, .response(status: 200, body: Data("one".utf8)))
        transport.on(url, .response(status: 200, body: Data("two".utf8)))
        transport.set(url, .response(status: 200, body: Data("three".utf8)))
        for _ in 0..<2 {
            let response = try await transport.get(HTTPRequest(url: url), limits: limits)
            XCTAssertEqual(response.body, Data("three".utf8))
        }
    }

    func testAResponderSeesEveryHopWithTheOriginalHeadersAndStillMeetsTheLimits() async throws {
        let transport = ScriptedHTTPTransport()
        let seen = Recorder()
        transport.respond { request in
            seen.add("\(request.url.path) \(request.headers["If-None-Match"] ?? "-")")
            return request.url.path == "/hop"
                ? .redirect(to: URL(string: "https://lists.example.test/ok")!) : .response(status: 200, body: Data("hi".utf8))
        }
        let limits = TransportLimits.hosts(["lists.example.test"], maximumBodyBytes: 100)
        let request = HTTPRequest(url: URL(string: "https://lists.example.test/hop")!, headers: ["If-None-Match": "v1"])
        let response = try await transport.get(request, limits: limits)
        XCTAssertEqual(response.body, Data("hi".utf8))
        XCTAssertEqual(seen.items, ["/hop v1", "/ok v1"])
        transport.respond { _ in .redirect(to: URL(string: "https://other.example.test/")!) }
        do {
            _ = try await transport.get(request, limits: limits)
            XCTFail("the host limit applies to a responder's redirects too")
        } catch { XCTAssertEqual(error, .refusedRedirect("https://other.example.test/")) }
    }
}

final class LiveFileSystemTests: XCTestCase {
    func testReplaceLeavesNoTemporaryFileAndAppliesTheModeDespiteTheUmask() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ports-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = LiveFileSystem()
        let file = root.appendingPathComponent("state.json")
        let previous = umask(0o077)
        defer { umask(previous) }
        try fs.replace(file, with: Data("{}".utf8), mode: 0o644, durable: true)
        XCTAssertEqual(try fs.list(root).map(\.lastPathComponent), ["state.json"])
        XCTAssertEqual(try fs.attributes(file).mode, 0o644)
    }

    func testATemporaryFileLeftByACrashIsClearedByTheNextReplace() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ports-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = LiveFileSystem()
        let file = root.appendingPathComponent("state.json")
        try Data("torn".utf8).write(to: root.appendingPathComponent(".state.json.tmp"))
        try fs.replace(file, with: Data("{}".utf8), mode: 0o600, durable: true)
        XCTAssertEqual(try fs.list(root).map(\.lastPathComponent), ["state.json"])
        XCTAssertEqual(try fs.read(file), Data("{}".utf8))
    }

    func testAMissingFileAndAnUnreadableFileAreToldApart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ports-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = LiveFileSystem()
        let file = root.appendingPathComponent("locked")
        try fs.replace(file, with: Data([1]), mode: 0o000, durable: false)
        XCTAssertThrowsError(try fs.read(root.appendingPathComponent("missing"))) {
            XCTAssertEqual($0 as? FileSystemError, .notFound(root.appendingPathComponent("missing").path))
        }
        if getuid() != 0 {
            XCTAssertThrowsError(try fs.read(file)) { XCTAssertEqual($0 as? FileSystemError, .permissionDenied(file.path)) }
        }
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var items: [String] { lock.withLock { values } }
}
