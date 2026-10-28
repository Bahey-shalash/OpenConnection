import PolicyCore
import XCTest

@testable import SubscriptionUpdater

/// BUG-SUB-05: the validators are saved before the caller applied the rules, so a restart in between keeps old rules with new validators.
final class SubscriptionRestartAfterFailedApplyTests: XCTestCase {
    private var directory: URL!
    private let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("subs-restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func makeUpdater() throws -> SubscriptionUpdater {
        let store = try SubscriptionStore(directory: directory)
        let clock = clock
        return SubscriptionUpdater(
            store: store, fetcher: HTTPSFetcher(protocolClasses: [StubProtocol.self]), clock: { clock.now }, backoff: BackoffPolicy(base: 300, maximum: 3600))
    }
    private func reply(_ body: String, etag: String) -> StubProtocol.Reply {
        .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": etag], body: Data(body.utf8))
    }

    /// Pins invariants.md D35, K34 and M23. The correct rule: after a restart, a 304 leaves the group with the new rules.
    func testNotModifiedAfterARestartThatLostTheApplyEndsWithTheNewRules() async throws {
        let config = SubscriptionConfig(id: "s1", url: "https://lists.example.com/list.txt", kind: .blocklist, groupID: "g1", updateInterval: 3600)
        let empty = Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true)])
        StubProtocol.reset { _ in self.reply("old.example.com\n", etag: "\"v1\"") }
        let first = try makeUpdater()
        try await first.add(config)
        let applied = try await first.update(id: "s1", policy: empty)
        // The second version is fetched and its validators and last-good rules are saved, but the caller never stores the returned policy.
        clock.advance(3601)
        StubProtocol.reset { _ in self.reply("new.example.com\n", etag: "\"v2\"") }
        let lost = try await first.update(id: "s1", policy: applied.policy)
        XCTAssertEqual(lost.policy.rules.compactMap { $0.destination?.value }, ["new.example.com"])
        // Restart: a new updater over the same folder; the policy on disk still has the old rules; the server answers 304 to the saved ETag.
        clock.advance(3601)
        StubProtocol.reset { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"v2\"")
            return .init(status: 304)
        }
        let restarted = try makeUpdater()
        let result = try await restarted.update(id: "s1", policy: applied.policy)
        XCTAssertEqual(result.outcome, .notModified)
        XCTExpectFailure("BUG-SUB-05: a 304 restores last-good rules only when the group is empty, so the old rules stay with the new validators")
        XCTAssertEqual(result.policy.rules.compactMap { $0.destination?.value }, ["new.example.com"])
    }
}
