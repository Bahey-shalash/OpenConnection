import PolicyCore
import XCTest

@testable import SubscriptionUpdater

/// Regression tests of BUG-SUB-01, -02, -04 and -06.
final class SubscriptionDefectFixTests: XCTestCase {
    private var directory: URL!
    private let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("subs-fix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func makeUpdater(_ protocolClass: AnyClass = StubProtocol.self) throws -> SubscriptionUpdater {
        let store = try SubscriptionStore(directory: directory)
        let clock = clock
        return SubscriptionUpdater(
            store: store, fetcher: HTTPSFetcher(protocolClasses: [protocolClass]), clock: { clock.now }, backoff: BackoffPolicy(base: 300, maximum: 3600))
    }
    private func config(_ id: String = "s1", group: String = "g1") -> SubscriptionConfig {
        SubscriptionConfig(id: id, url: "https://lists.example.com/\(id).txt", kind: .blocklist, groupID: group, updateInterval: 3600)
    }

    /// BUG-SUB-01: a cancelled fetch is not a list failure.
    func testCancelledFetchLeavesTheStateAndStartsNoBackoff() async throws {
        let updater = try makeUpdater(HangingProtocol.self)
        try await updater.add(config())
        let policy = Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true)])
        let before = try await updater.statuses()
        let task = Task { try await updater.update(id: "s1", policy: policy) }
        // Wait until the request reached the protocol, then cancel.
        while !HangingProtocol.started { await Task.yield() }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled update must throw")
        } catch {
            XCTAssertEqual(error as? FetchError, .cancelled)
        }
        let after = try await updater.statuses()
        XCTAssertEqual(after, before)
        XCTAssertEqual(after.first?.consecutiveFailures, 0)
    }

    /// BUG-SUB-02: CRLF and CR lists number their lines like LF lists.
    func testLineNumbersAreTheSameForCRLFAndCR() throws {
        let lines = ["||ok.example.com^", "||bad_domain^", "||also.example.com^", "||bad2_domain^"]
        for separator in ["\n", "\r\n", "\r"] {
            let parsed = try AdblockListParser.parse(Data(lines.joined(separator: separator).utf8))
            XCTAssertEqual(parsed.invalidLineNumbers, [2, 4], "separator \(separator.debugDescription)")
            XCTAssertEqual(parsed.domains, ["also.example.com", "ok.example.com"])
        }
        XCTAssertEqual(ListText.splitLines("a\r\nb\r\n\r\nc"), ["a", "b", "", "c"])
        XCTAssertEqual(ListText.splitLines("a\n\rb"), ["a", "", "b"])
    }

    /// BUG-SUB-04: an ordinary exception does not remove a `$important` block, and still removes an ordinary one.
    func testExceptionDoesNotRemoveAnImportantBlock() throws {
        let list = "||locked.example.com^$important\n||plain.example.com^\n@@||locked.example.com^\n@@||plain.example.com^\n"
        let parsed = try AdblockListParser.parse(Data(list.utf8))
        XCTAssertEqual(parsed.domains, ["locked.example.com"])
        XCTAssertEqual(parsed.domainsRemovedByExceptions, 1)
    }

    /// BUG-SUB-06: a store failure on a later list keeps the results of the earlier lists.
    func testUpdateDueKeepsEarlierResultsWhenALaterListFails() async throws {
        let directory = directory!
        StubProtocol.reset { request in
            // The second list's download makes the store folder unwritable, so saving its state throws.
            if request.url?.lastPathComponent == "s2.txt" { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path) }
            return .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("ads.example.com\n".utf8))
        }
        let updater = try makeUpdater()
        try await updater.add(config("s1", group: "g1"))
        try await updater.add(config("s2", group: "g2"))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        let policy = Policy(
            rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true), RuleGroup(id: "g2", enabled: true, isBlocklist: true)])
        let (merged, results) = try await updater.updateDue(policy: policy)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(merged.rules.count, 1)
    }
}

/// A protocol that never answers, so a cancel is the only way the task ends.
final class HangingProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var started = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.started = true }
    override func stopLoading() {}
}
