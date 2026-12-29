import Foundation
import PolicyWire
import SharedTestSupport
import SubscriptionUpdater
import Testing

@testable import DaemonHost

/// The test that sets the process-wide `ServiceLog.shared` sink: no other test of this package sets it, and the sink keeps only the
/// unreadable-store lines of the online lists, so tests running beside it in parallel cannot add to what it counts.
struct SubscriptionSchedulerTests {
    private let scratch = ScratchFolder("daemon-subs-scheduler")

    /// BUG-DMN-02: an unreadable list store is reported as such, and the scheduled pass logs it.
    @Test("an unreadable list store is reported, not taken for no lists")
    func unreadableListStoreIsReportedNotTakenForNoLists() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        _ = try await manager.add(SubscriptionHost.descriptor)
        // A directory in the file's place: a read fails with an I/O error, which is not damage and is not set aside.
        let records = URL(fileURLWithPath: h.settings.resolvedSubscriptionsPath).appendingPathComponent("subscriptions.json")
        try FileManager.default.removeItem(at: records)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: false)
        let logged = ValueRecorder<String>()
        ServiceLog.shared.setSink { category, level, text, _ in
            if category == .subscriptions, level == .error, text.contains("the list store is unreadable") { logged.add(text) }
        }
        defer { ServiceLog.shared.setSink(nil) }
        let runs = await scheduler.runDue()
        #expect(runs.isEmpty)
        #expect(logged.all.count == 1, "the scheduled pass says why nothing was updated")
        let run = await scheduler.updateNow(id: "ads")
        #expect(run.outcome == .failed("The online list store is unreadable"))
    }

    @Test("a damaged list store is set aside and reported, and a list can be added again")
    func damagedListStoreIsSetAsideAndReported() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        _ = try await manager.add(SubscriptionHost.descriptor)
        let directory = URL(fileURLWithPath: h.settings.resolvedSubscriptionsPath)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("subscriptions.json"))
        #expect(try await manager.list().isEmpty)
        #expect(try await manager.storeStatus().unreadableCopy == "subscriptions.json.unreadable")
        #expect(try Data(contentsOf: directory.appendingPathComponent("subscriptions.json.unreadable")) == Data("not json".utf8))
        _ = try await manager.add(SubscriptionHost.descriptor)
        #expect(try await manager.list().map(\.descriptor.id) == ["ads"])
        #expect(try await manager.storeStatus().unreadableCopy == nil)
    }

    /// Before, a list that could not be written was downloaded, parsed and written again every five seconds for as long as it failed.
    @Test("a write that keeps failing is retried less and less often", arguments: [(1, 5.0), (2, 10), (3, 20), (6, 160), (12, 3600), (5000, 3600)])
    func aWriteThatKeepsFailingIsRetriedLessAndLessOften(failedPasses: Int, seconds: TimeInterval) {
        #expect(SubscriptionScheduler.retryDelay(failedPasses: failedPasses, minimumGap: 5, maximum: 3600) == seconds)
    }
}
