import Foundation
import PolicyCore
import Testing

@testable import SubscriptionUpdater

/// Regression tests for cancelled fetches and for store failures on a later list.
extension SubscriptionUpdaterTests {
    /// A cancelled fetch is not a list failure.
    @Test("a cancelled fetch leaves the state and starts no backoff")
    func cancelledFetchLeavesTheStateAndStartsNoBackoff() async throws {
        let hanging = HangingTransport()
        let updater = try makeUpdater(transport: hanging)
        try await updater.add(config())
        let policy = emptyPolicy()
        let before = try await updater.statuses()
        let task = Task { try await updater.update(id: "s1", policy: policy) }
        // Wait until the request reached the transport, then cancel.
        while !hanging.started { await Task.yield() }
        task.cancel()
        let error = await #expect(throws: FetchError.self, "a cancelled update must throw") { try await task.value }
        #expect(error == .cancelled)
        let after = try await updater.statuses()
        #expect(after == before)
        #expect(after.first?.consecutiveFailures == 0)
    }

    /// A store failure on a later list keeps the results of the earlier lists.
    @Test("updating what is due keeps earlier results when a later list fails")
    func updateDueKeepsEarlierResultsWhenALaterListFails() async throws {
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
        try await updater.add(SubscriptionConfig(id: "s1", url: "https://lists.example.com/s1.txt", kind: .blocklist, groupID: "g1", updateInterval: 3600))
        try await updater.add(SubscriptionConfig(id: "s2", url: "https://lists.example.com/s2.txt", kind: .blocklist, groupID: "g2", updateInterval: 3600))
        let policy = Policy(
            rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true), RuleGroup(id: "g2", enabled: true, isBlocklist: true)])
        let (merged, results) = try await updater.updateDue(policy: policy)
        #expect(results.count == 1)
        #expect(merged.rules.count == 1)
    }
}
