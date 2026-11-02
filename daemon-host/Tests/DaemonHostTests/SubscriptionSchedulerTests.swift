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
        let records = URL(fileURLWithPath: h.settings.resolvedSubscriptionsPath).appendingPathComponent("subscriptions.json")
        try Data("not json".utf8).write(to: records)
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
}
