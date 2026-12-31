import Foundation
import PolicyCore
import PolicyWire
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

    /// The app keeps a list's name with its group, and dropped the name when the group only came with the first download.
    @Test("a new list has its group at once, empty until the first download")
    func newListHasItsGroupAtOnce() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        h.network.reset { _ in .init(status: 503, headers: [:], body: Data()) }
        let manager = try #require(h.runtime.subscriptionManager)
        _ = try await manager.add(SubscriptionHost.descriptor)
        let added = await h.runtime.configuration.snapshot().configuration.policy
        let group = try #require(added.groups?.first { $0.id == "ads-group" })
        #expect(group.isBlocklist && group.enabled)
        #expect(added.rules.isEmpty)
        // A second list for a group that is there changes nothing in it.
        h.network.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("ads.example.com\n".utf8)) }
        _ = try await manager.update(id: "ads", force: true)
        var second = SubscriptionHost.descriptor
        second.id = "more"
        second.url = "https://lists.example.com/more.txt"
        _ = try await manager.add(second)
        let both = await h.runtime.configuration.snapshot().configuration.policy
        #expect(both.rules.filter { $0.groupID == "ads-group" }.count == 1)
        #expect(both.groups?.count == 1)
    }

    @Test("a list whose group cannot be saved is not registered")
    func listWhoseGroupCannotBeSavedIsNotRegistered() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let configuration = URL(fileURLWithPath: h.settings.configurationPath)
        let kept = try Data(contentsOf: configuration)
        // A folder in the file's place: the list is recorded elsewhere and saves, the rules file does not.
        try FileManager.default.removeItem(at: configuration)
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { _ = try await manager.add(SubscriptionHost.descriptor) }
        #expect(try await manager.list().isEmpty)
        try FileManager.default.removeItem(at: configuration)
        try kept.write(to: configuration)
    }

    /// Every other list that is updated at that moment changes the configuration too.
    @Test("a list is removed with its rules while others change the configuration")
    func listIsRemovedWhileOthersChangeTheConfiguration() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        h.network.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("ads.example.com\n".utf8)) }
        let manager = try #require(h.runtime.subscriptionManager)
        let configuration = h.runtime.configuration
        _ = try await manager.add(SubscriptionHost.descriptor)
        #expect(try await manager.update(id: "ads", force: true).applied)
        let others = (0..<20).map { number in Task { try await configuration.createGroupIfMissing(RuleGroup(id: "other-\(number)")) } }
        // The first of them is being saved or has just been: the rest wait for their turn, in front of the removal.
        while await configuration.currentPolicy().groups?.contains(where: { $0.id.hasPrefix("other-") }) != true { await Task.yield() }
        try await manager.remove(id: "ads", deleteRules: true)
        for other in others { try await other.value }
        #expect(try await manager.list().isEmpty)
        let left = await configuration.currentPolicy()
        #expect(left.rules.isEmpty)
        #expect(left.groups?.map(\.id).sorted() == (0..<20).map { "other-\($0)" }.sorted())
    }
}
