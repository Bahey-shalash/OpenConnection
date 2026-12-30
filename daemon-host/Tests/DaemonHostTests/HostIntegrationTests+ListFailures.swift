import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import SubscriptionUpdater
import Testing

@testable import DaemonHost

/// What a failing list looks like from outside the service, and what the service does about it with nobody watching.
extension HostIntegrationTests {
    private func readOnly(_ folder: URL, _ on: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: folder.path)
    }

    @Test("a failing list says when it last worked, when it failed, why and when it tries again")
    func failingListSaysWhenAndWhy() async throws {
        let f = try await fixture()
        let manager = try #require(f.runtime.subscriptionManager)
        let scheduler = try #require(f.runtime.subscriptions)
        let good = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in good }
        try await #require(f.runtime.subscriptionUpdater).add(subscription)
        await scheduler.runDue()
        let worked = f.clock.now
        f.network.reset { _ in .init(status: 503) }
        f.clock.advance(3601)
        await scheduler.runDue()
        let info = try #require(try await manager.list().first)
        #expect(info.phase == .failing)
        #expect(info.lastSuccess == worked)
        #expect(info.lastAttempt == f.clock.now)
        #expect(info.lastError == "The server answered with HTTP status 503 (the server has a problem)")
        #expect(info.nextDue == f.clock.now.addingTimeInterval(300))
        #expect(info.ruleCount == 1 && info.consecutiveFailures == 1)
        let rules = await f.runtime.configuration.snapshot().configuration.policy.rules
        #expect(rules.filter { $0.groupID == "ads-group" }.count == 1)
    }

    @Test("a list whose rules cannot be saved shows as failing until they are, and an ordinary update writes the kept download")
    func rulesThatCannotBeSavedShowOnTheList() async throws {
        let f = try await fixture()
        defer { try? readOnly(f.folder, false) }
        let good = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in good }
        let manager = try #require(f.runtime.subscriptionManager)
        let scheduler = try #require(f.runtime.subscriptions)
        try await #require(f.runtime.subscriptionUpdater).add(subscription)
        try readOnly(f.folder, true)
        await scheduler.runDue()
        var info = try #require(try await manager.list().first)
        #expect(info.phase == .failing && info.lastSuccess == nil && info.ruleCount == 0)
        #expect(info.lastAttempt == f.clock.now)
        #expect(info.lastError?.hasPrefix("The list was downloaded, but its rules could not be saved") == true)
        #expect(info.nextDue == f.clock.now.addingTimeInterval(5))
        await scheduler.runDue()
        info = try #require(try await manager.list().first)
        #expect(info.consecutiveFailures == 2)
        #expect(info.nextDue == f.clock.now.addingTimeInterval(10), "the shown time follows the wait")
        try readOnly(f.folder, false)
        let run = await scheduler.updateNow(id: "ads", force: false)
        #expect(run.applied)
        #expect(f.network.requestCount == 1, "nothing was downloaded again")
        info = try #require(try await manager.list().first)
        #expect(info.phase == .upToDate && info.lastError == nil && info.consecutiveFailures == 0 && info.ruleCount == 1)
    }

    @Test("a list removed while its rules waited to be saved does not come back")
    func removedListDoesNotComeBack() async throws {
        let f = try await fixture()
        defer { try? readOnly(f.folder, false) }
        let good = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in good }
        let updater = try #require(f.runtime.subscriptionUpdater)
        let scheduler = try #require(f.runtime.subscriptions)
        try await updater.add(subscription)
        try readOnly(f.folder, true)
        await scheduler.runDue()
        try await updater.remove(id: "ads")
        try readOnly(f.folder, false)
        let runs = await scheduler.runDue()
        #expect(runs.isEmpty)
        let rules = await f.runtime.configuration.snapshot().configuration.policy.rules
        #expect(rules.isEmpty)
    }

    @Test("a list whose store cannot be written says so itself, until it can")
    func unwritableStoreShowsOnTheList() async throws {
        let f = try await fixture()
        let lists = URL(fileURLWithPath: f.settings.resolvedSubscriptionsPath)
        defer { try? readOnly(lists, false) }
        let good = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in good }
        let manager = try #require(f.runtime.subscriptionManager)
        let scheduler = try #require(f.runtime.subscriptions)
        try await #require(f.runtime.subscriptionUpdater).add(subscription)
        try readOnly(lists, true)
        await scheduler.runDue()
        var info = try #require(try await manager.list().first)
        #expect(info.phase == .failing && info.lastAttempt == f.clock.now)
        #expect(info.lastError?.hasPrefix("The result of the last update could not be saved") == true)
        // A server that fails while nothing can be written shows as well.
        f.network.reset { _ in .init(status: 503) }
        f.clock.advance(60)
        await scheduler.runDue()
        info = try #require(try await manager.list().first)
        #expect(info.phase == .failing && info.lastAttempt == f.clock.now)
        try readOnly(lists, false)
        f.network.reset { _ in good }
        await scheduler.runDue()
        info = try #require(try await manager.list().first)
        #expect(info.phase == .upToDate && info.lastError == nil && info.ruleCount == 1)
    }

    /// The list stays due when its record cannot be saved; before, it was downloaded again every five seconds for as long as that lasted.
    @Test("a list whose record cannot be saved is downloaded less and less often")
    func unsavedRecordIsNotDownloadedEveryFewSeconds() async throws {
        let f = try await fixture()
        let good = list("ads.example.com\n", etag: "\"v1\"")
        f.network.reset { _ in good }
        let scheduler = try #require(f.runtime.subscriptions)
        try await #require(f.runtime.subscriptionUpdater).add(subscription)
        // A file where the folder of last good versions belongs: the record cannot be saved, the rules can.
        let lastGood = URL(fileURLWithPath: f.settings.resolvedSubscriptionsPath).appendingPathComponent("last-good")
        try Data().write(to: lastGood)
        await scheduler.start()
        await f.clock.manual.waitForSleepers(2)
        #expect(f.network.requestCount == 1)
        for (wait, requests) in [(5.0, 2), (5, 2), (5, 3), (19, 3), (1, 4)] {
            f.clock.advance(wait)
            await f.clock.manual.waitForSleepers(2)
            #expect(f.network.requestCount == requests)
        }
        await scheduler.stop()
    }
}
