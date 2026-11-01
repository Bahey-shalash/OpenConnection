import Foundation
import SharedTestSupport
import SubscriptionUpdater
import Testing

@testable import DaemonHost

struct SubscriptionManagerTests {
    private let scratch = ScratchFolder("daemon-subs-manager")

    /// BUG-DMN-01: when the rules cannot be deleted the list stays registered, so a retry is possible and nothing is half removed.
    @Test("a list whose rules cannot be deleted stays registered until a retry succeeds")
    func listWhoseRulesCannotBeDeletedStaysRegisteredUntilARetrySucceeds() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.folder.path) }
        h.network.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": "\"v1\""], body: Data("ads.example.com\n".utf8)) }
        let manager = try #require(h.runtime.subscriptionManager)
        _ = try await manager.add(SubscriptionHost.descriptor)
        let updated = try await manager.update(id: "ads", force: true)
        #expect(updated.applied)
        // The configuration folder is read-only: the group delete cannot be saved.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.folder.path)
        await #expect(throws: (any Error).self, "the delete must fail") { try await manager.remove(id: "ads", deleteRules: true) }
        let listed = try await manager.list()
        #expect(listed.map(\.descriptor.id) == ["ads"], "the list is still registered")
        let rules = await h.runtime.configuration.snapshot().configuration.policy.rules
        #expect(rules.filter { $0.groupID == "ads-group" }.count == 1)
        // Storage works again: the same call now removes the list and its rules.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.folder.path)
        try await manager.remove(id: "ads", deleteRules: true)
        let after = try await manager.list()
        #expect(after.isEmpty)
        let left = await h.runtime.configuration.snapshot().configuration.policy.rules
        #expect(left.filter { $0.groupID == "ads-group" }.isEmpty)
    }
}
