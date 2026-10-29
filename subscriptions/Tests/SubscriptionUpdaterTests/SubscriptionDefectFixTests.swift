import FileSystemPort
import HTTPTransport
import PolicyCore
import PortsTestSupport
import XCTest

@testable import SubscriptionUpdater

/// Regression tests of BUG-SUB-01, -02, -04 and -06.
final class SubscriptionDefectFixTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/subs-fix")
    private let fileSystem = InMemoryFileSystem()
    private let net = StubNetwork()
    private let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))

    override func setUpWithError() throws { try fileSystem.createDirectory(directory, mode: 0o700) }

    private func makeUpdater(transport: (any HTTPTransport)? = nil) throws -> SubscriptionUpdater {
        let store = try SubscriptionStore(directory: directory, fileSystem: fileSystem)
        let clock = clock
        return SubscriptionUpdater(
            store: store, fetcher: HTTPSFetcher(transport: transport ?? net.transport), clock: clock, backoff: BackoffPolicy(base: 300, maximum: 3600))
    }
    private func config(_ id: String = "s1", group: String = "g1") -> SubscriptionConfig {
        SubscriptionConfig(id: id, url: "https://lists.example.com/\(id).txt", kind: .blocklist, groupID: group, updateInterval: 3600)
    }

    /// BUG-SUB-01: a cancelled fetch is not a list failure.
    func testCancelledFetchLeavesTheStateAndStartsNoBackoff() async throws {
        let hanging = HangingTransport()
        let updater = try makeUpdater(transport: hanging)
        try await updater.add(config())
        let policy = Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true)])
        let before = try await updater.statuses()
        let task = Task { try await updater.update(id: "s1", policy: policy) }
        // Wait until the request reached the transport, then cancel.
        while !hanging.started { await Task.yield() }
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
        let fileSystem = fileSystem
        net.reset { request in
            // The second list's download is refused as HTML and the store refuses the write that records that failure, so it throws.
            // (A successful download writes nothing until the caller commits it.)
            if request.url.lastPathComponent == "s2.txt" {
                fileSystem.failNext(.replace)
                return .init(status: 200, headers: ["Content-Type": "text/html"], body: Data("<html><body>moved</body></html>".utf8))
            }
            return .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("ads.example.com\n".utf8))
        }
        let updater = try makeUpdater()
        try await updater.add(config("s1", group: "g1"))
        try await updater.add(config("s2", group: "g2"))
        let policy = Policy(
            rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true), RuleGroup(id: "g2", enabled: true, isBlocklist: true)])
        let (merged, results) = try await updater.updateDue(policy: policy)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(merged.rules.count, 1)
    }
}
