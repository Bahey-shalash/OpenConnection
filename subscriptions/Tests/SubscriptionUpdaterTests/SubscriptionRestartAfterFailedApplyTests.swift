import FileSystemPort
import PolicyCore
import PortsTestSupport
import XCTest

@testable import SubscriptionUpdater

/// BUG-SUB-05 and SRP-SUB-03: a new version is recorded as live only when the caller commits it after storing the policy, so a failed
/// apply, or a restart before the commit, leaves the old version recorded and the list is fetched again.
final class SubscriptionRestartAfterFailedApplyTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/subs-restart")
    private let fileSystem = InMemoryFileSystem()
    private let net = StubNetwork()
    private let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
    private let config = SubscriptionConfig(id: "s1", url: "https://lists.example.com/list.txt", kind: .blocklist, groupID: "g1", updateInterval: 3600)
    private let empty = Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true)])

    override func setUpWithError() throws { try fileSystem.createDirectory(directory, mode: 0o700) }

    /// A new updater over the same folder, as after a restart.
    private func makeUpdater() throws -> SubscriptionUpdater {
        let store = try SubscriptionStore(directory: directory, fileSystem: fileSystem)
        return SubscriptionUpdater(
            store: store, fetcher: HTTPSFetcher(transport: net.transport), clock: clock, backoff: BackoffPolicy(base: 300, maximum: 3600))
    }
    private func reply(_ body: String, etag: String) -> StubNetwork.Reply {
        .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": etag], body: Data(body.utf8))
    }
    private func domains(_ policy: Policy) -> [String] { policy.rules.compactMap { $0.destination?.value } }
    private func stored() throws -> SubscriptionRecord { try XCTUnwrap(SubscriptionStore(directory: directory, fileSystem: fileSystem).load().first) }
    private func storedLastGood() throws -> [String] {
        try SubscriptionStore(directory: directory, fileSystem: fileSystem).loadLastGood(id: "s1")?.compactMap { $0.destination?.value } ?? []
    }

    /// The first version fetched, applied by the caller and committed.
    private func firstVersionLive(_ updater: SubscriptionUpdater) async throws -> Policy {
        net.reset { _ in self.reply("old.example.com\n", etag: "\"v1\"") }
        try await updater.add(config)
        let first = try await updater.prepare(id: "s1", policy: empty)
        try await updater.commit(try XCTUnwrap(first.pending))
        return first.policy
    }

    /// Fixes BUG-SUB-05 (invariants.md D35, K34, M23): the apply of the second version fails, so nothing about it is recorded. After a
    /// restart (a new updater over the same store) the list is fetched with the old validators and the new version arrives again.
    func testAFailedApplyLeavesTheStoredStateAtTheOldVersionAcrossARestart() async throws {
        let first = try await makeUpdater()
        let live = try await firstVersionLive(first)
        let before = try stored()
        XCTAssertEqual(before.state.etag, "\"v1\"")
        XCTAssertEqual(before.state.ruleCount, 1)
        clock.advance(by: 3601)
        net.reset { _ in self.reply("new.example.com\nnewer.example.com\n", etag: "\"v2\"") }
        let prepared = try await first.prepare(id: "s1", policy: live)
        XCTAssertEqual(prepared.outcome, .updated(ruleCount: 2))
        XCTAssertEqual(domains(prepared.policy).sorted(), ["new.example.com", "newer.example.com"])
        // The caller's apply fails here: it never commits.
        XCTAssertEqual(try stored(), before, "the record is exactly as it was: validators, counts, schedule")
        XCTAssertEqual(try storedLastGood(), ["old.example.com"], "the last good rules are still the version that is live")
        // Restart: a new updater over the same folder; the policy on disk still has the old rules.
        let restarted = try makeUpdater()
        let due = try await restarted.dueIDs()
        XCTAssertEqual(due, ["s1"], "the list is still due")
        net.reset { request in
            XCTAssertEqual(request.headers["If-None-Match"], "\"v1\"", "the validators are the ones of the version that is live")
            return self.reply("new.example.com\nnewer.example.com\n", etag: "\"v2\"")
        }
        let again = try await restarted.prepare(id: "s1", policy: live)
        XCTAssertEqual(again.outcome, .updated(ruleCount: 2))
        XCTAssertEqual(domains(again.policy).sorted(), ["new.example.com", "newer.example.com"])
    }

    /// A 304 after the restart finds the old version recorded and the old rules in the policy: nothing to restore, nothing lost.
    func testNotModifiedAfterARestartThatLostTheApplyKeepsTheOldRulesConsistent() async throws {
        let first = try await makeUpdater()
        let live = try await firstVersionLive(first)
        clock.advance(by: 3601)
        net.reset { _ in self.reply("new.example.com\n", etag: "\"v2\"") }
        _ = try await first.prepare(id: "s1", policy: live)  // fetched, never committed
        clock.advance(by: 3601)
        net.reset { request in
            XCTAssertEqual(request.headers["If-None-Match"], "\"v1\"")
            return .init(status: 304)
        }
        let result = try await makeUpdater().prepare(id: "s1", policy: live)
        XCTAssertEqual(result.outcome, .notModified)
        XCTAssertEqual(domains(result.policy), ["old.example.com"])
    }

    func testCommittingAfterTheApplyRecordsTheNewVersion() async throws {
        let first = try await makeUpdater()
        let live = try await firstVersionLive(first)
        clock.advance(by: 3601)
        net.reset { _ in self.reply("new.example.com\n", etag: "\"v2\"") }
        let prepared = try await first.prepare(id: "s1", policy: live)
        try await first.commit(try XCTUnwrap(prepared.pending))
        let record = try stored()
        XCTAssertEqual(record.state.etag, "\"v2\"")
        XCTAssertEqual(record.state.lastSuccess, clock.now())
        XCTAssertEqual(record.state.nextDue, clock.now().addingTimeInterval(3600))
        XCTAssertEqual(try storedLastGood(), ["new.example.com"])
        XCTAssertEqual(SubscriptionStatus(record), prepared.status)
    }

    func testANotModifiedAnswerIsCommittedLikeAnyOther() async throws {
        let first = try await makeUpdater()
        let live = try await firstVersionLive(first)
        let lastSuccess = try stored().state.lastSuccess
        clock.advance(by: 3601)
        net.reset { _ in .init(status: 304) }
        let prepared = try await first.prepare(id: "s1", policy: live)
        XCTAssertEqual(try stored().state.lastSuccess, lastSuccess, "nothing is recorded before the commit")
        try await first.commit(try XCTUnwrap(prepared.pending))
        XCTAssertEqual(try stored().state.lastSuccess, clock.now())
        XCTAssertEqual(try stored().state.etag, "\"v1\"", "a 304 keeps the validators")
        XCTAssertEqual(try storedLastGood(), ["old.example.com"])
    }

    func testAFailedAttemptIsRecordedAtOnceBecauseItChangesNoRules() async throws {
        let first = try await makeUpdater()
        let live = try await firstVersionLive(first)
        clock.advance(by: 3601)
        net.reset { _ in .init(status: 500) }
        let result = try await first.prepare(id: "s1", policy: live)
        XCTAssertNil(result.pending)
        XCTAssertEqual(try stored().state.consecutiveFailures, 1)
        XCTAssertEqual(try stored().state.etag, "\"v1\"")
    }

    func testCommittingAListThatWasRemovedLeavesItRemovedAndWritesNoLastGoodFile() async throws {
        let updater = try await makeUpdater()
        net.reset { _ in self.reply("old.example.com\n", etag: "\"v1\"") }
        try await updater.add(config)
        let prepared = try await updater.prepare(id: "s1", policy: empty)
        try await updater.remove(id: "s1")
        try await updater.commit(try XCTUnwrap(prepared.pending))
        let store = try SubscriptionStore(directory: directory, fileSystem: fileSystem)
        XCTAssertEqual(try store.load(), [])
        XCTAssertNil(try store.loadLastGood(id: "s1"))
    }
}
