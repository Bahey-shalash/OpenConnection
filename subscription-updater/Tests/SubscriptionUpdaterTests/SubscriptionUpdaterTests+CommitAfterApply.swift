import FileSystemPort
import Foundation
import PolicyCore
import SharedTestSupport
import Testing

@testable import SubscriptionUpdater

/// BUG-SUB-05 and SRP-SUB-03: a new version is recorded as live only when the caller commits it after storing the policy, so a failed
/// apply, or a restart before the commit, leaves the old version recorded and the list is fetched again.
extension SubscriptionUpdaterTests {
    private func reply(_ body: String, etag: String) -> StubNetwork.Reply {
        .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": etag], body: Data(body.utf8))
    }
    private func domains(_ policy: Policy) -> [String] { policy.rules.compactMap { $0.destination?.value } }
    private func stored() throws -> SubscriptionRecord { try #require(SubscriptionStore(directory: dir, fileSystem: fileSystem).load().first) }
    private func storedLastGood() throws -> [String] {
        try SubscriptionStore(directory: dir, fileSystem: fileSystem).loadLastGood(id: "s1")?.compactMap { $0.destination?.value } ?? []
    }

    /// The first version fetched, applied by the caller and committed.
    private func firstVersionLive(_ updater: SubscriptionUpdater) async throws -> Policy {
        net.reset { _ in self.reply("old.example.com\n", etag: "\"v1\"") }
        try await updater.add(config())
        let first = try await updater.prepare(id: "s1", policy: emptyPolicy())
        try await updater.commit(try #require(first.pending))
        return first.policy
    }

    /// Fixes BUG-SUB-05 (invariants.md D35, K34, M23): the apply of the second version fails, so nothing about it is recorded. After a
    /// restart (a new updater over the same store) the list is fetched with the old validators and the new version arrives again.
    @Test("a failed apply leaves the stored state at the old version across a restart")
    func failedApplyLeavesTheStoredStateAtTheOldVersionAcrossARestart() async throws {
        let first = try makeUpdater()
        let live = try await firstVersionLive(first)
        let before = try stored()
        #expect(before.state.etag == "\"v1\"")
        #expect(before.state.ruleCount == 1)
        clock.advance(by: 3601)
        net.reset { _ in self.reply("new.example.com\nnewer.example.com\n", etag: "\"v2\"") }
        let prepared = try await first.prepare(id: "s1", policy: live)
        #expect(prepared.outcome == .updated(ruleCount: 2))
        #expect(domains(prepared.policy).sorted() == ["new.example.com", "newer.example.com"])
        // The caller's apply fails here: it never commits.
        #expect(try stored() == before, "the record is exactly as it was: validators, counts, schedule")
        #expect(try storedLastGood() == ["old.example.com"], "the last good rules are still the version that is live")
        // Restart: a new updater over the same folder; the policy on disk still has the old rules.
        let restarted = try makeUpdater()
        let due = try await restarted.dueIDs()
        #expect(due == ["s1"], "the list is still due")
        let sent = LockedBox<String?>(nil)
        net.reset { request in
            sent.value = request.headers["If-None-Match"]
            return self.reply("new.example.com\nnewer.example.com\n", etag: "\"v2\"")
        }
        let again = try await restarted.prepare(id: "s1", policy: live)
        #expect(sent.value == "\"v1\"", "the validators are the ones of the version that is live")
        #expect(again.outcome == .updated(ruleCount: 2))
        #expect(domains(again.policy).sorted() == ["new.example.com", "newer.example.com"])
    }

    /// A 304 after the restart finds the old version recorded and the old rules in the policy: nothing to restore, nothing lost.
    @Test("a not-modified answer after a restart that lost the apply keeps the old rules consistent")
    func notModifiedAfterARestartThatLostTheApplyKeepsTheOldRulesConsistent() async throws {
        let first = try makeUpdater()
        let live = try await firstVersionLive(first)
        clock.advance(by: 3601)
        net.reset { _ in self.reply("new.example.com\n", etag: "\"v2\"") }
        _ = try await first.prepare(id: "s1", policy: live)  // fetched, never committed
        clock.advance(by: 3601)
        let sent = LockedBox<String?>(nil)
        net.reset { request in
            sent.value = request.headers["If-None-Match"]
            return .init(status: 304)
        }
        let result = try await makeUpdater().prepare(id: "s1", policy: live)
        #expect(sent.value == "\"v1\"")
        #expect(result.outcome == .notModified)
        #expect(domains(result.policy) == ["old.example.com"])
    }

    @Test("committing after the apply records the new version")
    func committingAfterTheApplyRecordsTheNewVersion() async throws {
        let first = try makeUpdater()
        let live = try await firstVersionLive(first)
        clock.advance(by: 3601)
        net.reset { _ in self.reply("new.example.com\n", etag: "\"v2\"") }
        let prepared = try await first.prepare(id: "s1", policy: live)
        try await first.commit(try #require(prepared.pending))
        let record = try stored()
        #expect(record.state.etag == "\"v2\"")
        #expect(record.state.lastSuccess == clock.now())
        #expect(record.state.nextDue == clock.now().addingTimeInterval(3600))
        #expect(try storedLastGood() == ["new.example.com"])
        #expect(SubscriptionStatus(record) == prepared.status)
    }

    @Test("a not-modified answer is committed like any other")
    func notModifiedAnswerIsCommittedLikeAnyOther() async throws {
        let first = try makeUpdater()
        let live = try await firstVersionLive(first)
        let lastSuccess = try stored().state.lastSuccess
        clock.advance(by: 3601)
        net.reset { _ in .init(status: 304) }
        let prepared = try await first.prepare(id: "s1", policy: live)
        #expect(try stored().state.lastSuccess == lastSuccess, "nothing is recorded before the commit")
        try await first.commit(try #require(prepared.pending))
        #expect(try stored().state.lastSuccess == clock.now())
        #expect(try stored().state.etag == "\"v1\"", "a 304 keeps the validators")
        #expect(try storedLastGood() == ["old.example.com"])
    }

    @Test("a failed attempt is recorded at once because it changes no rules")
    func failedAttemptIsRecordedAtOnceBecauseItChangesNoRules() async throws {
        let first = try makeUpdater()
        let live = try await firstVersionLive(first)
        clock.advance(by: 3601)
        net.reset { _ in .init(status: 500) }
        let result = try await first.prepare(id: "s1", policy: live)
        #expect(result.pending == nil)
        #expect(try stored().state.consecutiveFailures == 1)
        #expect(try stored().state.etag == "\"v1\"")
    }

    @Test("committing a list that was removed leaves it removed and writes no last-good file")
    func committingAListThatWasRemovedLeavesItRemovedAndWritesNoLastGoodFile() async throws {
        let updater = try makeUpdater()
        net.reset { _ in self.reply("old.example.com\n", etag: "\"v1\"") }
        try await updater.add(config())
        let prepared = try await updater.prepare(id: "s1", policy: emptyPolicy())
        try await updater.remove(id: "s1")
        try await updater.commit(try #require(prepared.pending))
        let store = try SubscriptionStore(directory: dir, fileSystem: fileSystem)
        #expect(try store.load() == [])
        #expect(try store.loadLastGood(id: "s1") == nil)
    }
}
