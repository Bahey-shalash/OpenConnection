import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What happens to an edit made while the app has lost the service and reconnects.
extension ConfigurationMirrorTests {
    /// Pins invariants.md X48 and K17 (BUG-MDL-04): an edit made while the service is away is refused, and the service's rules stay shown.
    @Test("an edit made while the service is away is refused")
    func editMadeWhileTheServiceIsAwayIsRefused() async throws {
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await backend.setPush(false)
        let model = AppGraph.testing(notifier: RecordingNotifier())
        try model.store.add(domainRule(.allow, "local.example.com", id: "local"))
        await model.store.attach(backend)
        #expect(model.store.isRemote)
        // A failed poll while the connection is being re-established reaches the model as "no client": the path ServiceConnection takes.
        model.service.reconnecting = true
        model.service.onClient?(nil)
        #expect(model.store.isRemote, "the service's snapshot stays on screen")
        #expect(model.store.mirror.serviceAway)
        #expect(model.store.rules.map(\.id) == ["remote"])
        #expect(throws: StoreError.invalid(RuleRepository.serviceAwayMessage)) {
            try model.store.add(domainRule(.deny, "while-away.example.com", id: "away"))
        }
        #expect(throws: (any Error).self) { try model.store.delete(ruleIDs: ["remote"]) }
        #expect(throws: (any Error).self) { try model.store.addProfile(Profile(id: "p", name: "Away")) }
        #expect(model.store.rules.map(\.id) == ["remote"])
        // The reconnect attaches again: the service's rules, no local file in between, and edits work.
        await model.store.attach(backend)
        #expect(!model.store.mirror.serviceAway)
        #expect(throws: Never.self) { try model.store.add(domainRule(.deny, "after.example.com", id: "after")) }
        await model.store.flushRemote()
        let service = await backend.configuration.policy.rules.map(\.id)
        #expect(Set(service) == ["remote", "after"])
        #expect(model.store.rule("away") == nil)
        // Leaving service mode for good returns to the local file as it was before the first attach.
        model.store.detach()
        #expect(!model.store.isRemote)
        #expect(model.store.rules.map(\.id) == ["local"])
    }

    @Test("a profile or a choice for new apps made while the service is away is refused, and the page shows what holds")
    func profileChosenWhileTheServiceIsAwayIsRefused() async throws {
        let backend = FakeBackend(rules: [])
        await backend.setPush(false)
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        await graph.store.attach(backend)
        try graph.store.addProfile(Profile(id: "travel", name: "Travel"))
        await graph.store.flushRemote()
        let mode = graph.controls.operationMode
        graph.store.mirror.suspendRemote()
        graph.controls.activateProfile("travel")
        #expect(graph.store.activeProfileID == nil)
        #expect(graph.controls.notice == RuleRepository.serviceAwayMessage)
        graph.controls.notice = nil
        graph.controls.operationMode = mode == .silentDeny ? .silentAllow : .silentDeny
        #expect(graph.controls.operationMode == mode)
        #expect(graph.controls.notice == RuleRepository.serviceAwayMessage)
        await graph.store.attach(backend)
        graph.controls.activateProfile("travel")
        #expect(graph.store.activeProfileID == "travel" && graph.controls.notice == nil)
    }

    @Test("rules approved or dismissed while the service is away are not said to be, because the service does not learn of it")
    func approvalsWhileTheServiceIsAwayAreRefused() async throws {
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await backend.setPush(false)
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        await graph.store.attach(backend)
        graph.store.repository.markUnapprovedWhenSeen("remote")
        graph.store.repository.expiredTemporary = [domainRule(.allow, "old.example.com", id: "old")]
        await graph.store.pushSettingsNow()
        graph.store.mirror.suspendRemote()
        var problems: [String] = []
        func actions(_ item: RuleSidebarItem) -> RuleActions {
            RuleActions(
                screen: graph.rulesScreen, repository: graph.store.repository, history: graph.history, item: item, report: { problems.append($0) },
                ask: { _ in }, showScope: { _ in })
        }
        actions(.unapproved).approve(["remote"])
        actions(.suggestion(.expiredTemporary)).dismiss(["old"])
        #expect(problems == [RuleRepository.serviceAwayMessage, RuleRepository.serviceAwayMessage])
        #expect(graph.history.said == nil && graph.history.undoName == nil)
        #expect(graph.rulesScreen.hasUnapproved(["remote"]))
        #expect(graph.store.repository.expiredTemporary.map(\.id) == ["old"])
        await graph.store.attach(backend)
        actions(.unapproved).approve(["remote"])
        actions(.suggestion(.expiredTemporary)).dismiss(["old"])
        #expect(!graph.rulesScreen.hasUnapproved(["remote"]))
        #expect(graph.store.repository.expiredTemporary.isEmpty)
    }

    /// Without a retry (a failed first connection or an explicit disconnect) the store goes back to the local file at once.
    @Test("a lost service without a retry returns to the local configuration")
    func lostServiceWithoutARetryReturnsToTheLocalConfiguration() async throws {
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await backend.setPush(false)
        let model = AppGraph.testing(notifier: RecordingNotifier())
        try model.store.add(domainRule(.allow, "local.example.com", id: "local"))
        await model.store.attach(backend)
        model.service.onClient?(nil)
        #expect(!model.store.isRemote)
        #expect(!model.store.mirror.serviceAway)
        #expect(model.store.rules.map(\.id) == ["local"])
    }
}

/// A connection that goes while it is still being read.
extension ConfigurationMirrorTests {
    @Test("a connection that drops while it is being read is not kept, so the next one is used")
    func aConnectionThatDropsWhileItIsBeingReadIsNotKept() async throws {
        let old = FakeBackend(rules: [domainRule(.deny, "old.example.com", id: "old")])
        await old.setPush(false)
        let store = makeStore(ManualClock())
        await old.holdNext(.settingsRead)
        let attaching = Task { await store.attach(old) }
        while await !old.isHolding(.settingsRead) { try await Task.sleep(for: .milliseconds(1)) }
        store.suspendRemote()
        await old.deliver(.settingsRead)
        await attaching.value
        #expect(!store.isRemote, "nothing is shown as coming from a connection that is gone")
        let next = FakeBackend(rules: [domainRule(.deny, "next.example.com", id: "next")])
        await next.setPush(false)
        await store.attach(next)
        #expect(store.rules.map(\.id) == ["next"])
    }
}
