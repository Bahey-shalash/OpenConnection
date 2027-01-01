import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// An edit that the service refuses goes back as a whole: also the names, the looks and the settings that the app wrote down with it.
@MainActor struct RefusedEditsTests {
    private let scratch = ScratchFolder("refused")
    private let backend = FakeBackend()
    private let clock = ManualClock()
    private let graph: AppGraph
    private var store: RuleStore { graph.store }
    private var repository: RuleRepository { graph.store.repository }

    init() async {
        graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        await backend.setPush(false)
        await store.attach(backend)
        await store.pushSettingsNow()
    }
    private func save() async {
        await store.flushRemote()
        await store.pushSettingsNow()
    }
    /// Another program changes the service's rules first, so the next edit of the app is refused.
    private func refused(_ edit: () throws -> Void) async throws {
        await backend.bump()
        try edit()
        await store.flushRemote()
        #expect(store.lastChangeFailed)
    }
    private func savedSettings() async throws -> SettingsEnvelope { try SettingsEnvelope.decode(await backend.settingsData) }

    @Test("a list the service refused to delete keeps its name, also after the next start")
    func listKeepsItsName() async throws {
        let group = try repository.addGroup(name: "My Ads", details: "mine", isBlocklist: true)
        await save()
        let before = repository.groupMetadata[group.id]
        try await refused { try repository.deleteGroup(group.id, deleteRules: true) }
        #expect(repository.groupMetadata[group.id] == before)
        #expect(graph.history.said?.text.hasPrefix("The change was not saved") == true, "the person is told")
        await store.pushSettingsNow()
        let next = makeStore()
        await next.attach(backend)
        #expect(next.repository.groupName(group.id) == "My Ads")
        next.detach()
    }

    @Test("a list the service did delete does not leave its name behind")
    func deletedListIsForgotten() async throws {
        let group = try repository.addGroup(name: "My Ads", isBlocklist: true)
        await save()
        try repository.deleteGroup(group.id, deleteRules: true)
        await save()
        #expect(repository.groupMetadata.isEmpty)
        #expect(try await savedSettings().groups.isEmpty)
    }

    @Test("a rule the service refused to delete still waits for a look")
    func ruleStaysUnapproved() async throws {
        try repository.add(domainRule(.allow, "a.example", id: "r"), approved: false)
        await save()
        let before = repository.metadata(for: "r")
        try await refused { try store.delete(ruleIDs: ["r"]) }
        #expect(repository.rule("r") != nil)
        #expect(repository.metadata(for: "r") == before)
    }

    @Test("what was done to a rule while its refused change was on the way stays, and so do the edits taken before")
    func laterNotesStay() async throws {
        for id in ["r", "s"] { try repository.add(domainRule(.allow, "\(id).example", id: id), approved: false) }
        await save()
        await backend.holdNext(.snapshot)
        await backend.bump()
        try repository.setEnabled(false, ruleIDs: ["r"])
        let sending = Task { await store.flushRemote() }
        while await !backend.isHolding(.snapshot) { try await Task.sleep(for: .milliseconds(1)) }
        repository.approve(ruleIDs: ["r", "s"])
        await backend.deliver(.snapshot)
        await sending.value
        #expect(store.lastChangeFailed)
        #expect(repository.rule("r")?.enabled != false)
        #expect(repository.metadata(for: "r").approved)
        #expect(repository.metadata(for: "s").approved)
    }

    @Test("edits that waited behind a refused one go back too, the last one first")
    func waitingEditsGoBackToo() async throws {
        let group = try repository.addGroup(name: "Work")
        await save()
        try await refused {
            try repository.add(domainRule(.allow, "new.example", id: "new"), approved: false)
            try repository.delete(ruleIDs: ["new"])
            try repository.deleteGroup(group.id, deleteRules: false)
        }
        #expect(repository.groupName(group.id) == "Work")
        #expect(repository.ruleMetadata.isEmpty)
    }

    @Test("an expired rule whose removal was refused is offered once")
    func expiredRuleIsOfferedOnce() async throws {
        var rule = domainRule(.allow, "a.example", id: "r")
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(5))
        try store.add(rule)
        await store.flushRemote()
        clock.advance(by: 6)
        try await refused { _ = try store.removeExpiredRules() }
        #expect(store.expiredTemporary.isEmpty, "it is still among the rules")
        _ = try store.removeExpiredRules()
        await store.flushRemote()
        #expect(store.expiredTemporary.map(\.id) == ["r"])
        try await refused { try repository.makeExpiredPermanent("r") }
        #expect(store.expiredTemporary.map(\.id) == ["r"], "no rule came of it, so it is still offered")
    }

    private func addEndedRule() async throws {
        var rule = domainRule(.allow, "a.example", id: "ended")
        rule.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(5))
        try store.add(rule)
        await save()
        clock.advance(by: 6)
    }

    @Test("nobody hears of it when the app may not delete an ended rule, or another app was first", arguments: [true, false])
    func aRefusedCleanupIsNoNews(belongsToAnother: Bool) async throws {
        try await addEndedRule()
        if belongsToAnother { await backend.refuseDeleting(["ended"]) } else { await backend.bump() }
        #expect(try store.removeExpiredRules() == 1)
        await store.flushRemote()
        #expect(store.rule("ended") != nil, "the service still has it")
        #expect(store.syncMessage == nil)
        #expect(graph.history.said == nil)
        try await refused { try store.add(domainRule(.allow, "b.example", id: "own")) }
        #expect(graph.history.said != nil, "what the person does is another matter")
        #expect(store.syncMessage != nil)
    }

    /// The settings that wait to be saved go now, as they do a moment later in the running app.
    private func letSettingsGo() async {
        let save = store.mirror.settingsSync.task
        await clock.waitForSleepers()
        clock.advance(by: 1)
        await save?.value
    }

    @Test("a person who is no administrator does not hear either that the notes about an ended rule were not saved")
    func theNotesOfACleanupAreNoNews() async throws {
        try await addEndedRule()
        await backend.refuseDeleting(["ended"])
        await backend.refuseSettings(.unauthorized)
        _ = try store.removeExpiredRules()
        await store.flushRemote()
        await letSettingsGo()
        #expect(graph.history.said == nil)
        #expect(store.syncMessage == nil)
        store.settings.monitor.recordHistory.toggle()
        _ = try store.removeExpiredRules()
        await store.flushRemote()
        await letSettingsGo()
        #expect(graph.history.said != nil, "a switch the person pressed in the same moment is another matter")
    }

    @Test("a change made while an ended rule is deleted does not share its refusal")
    func anEditIsSentApartFromTheCleanup() async throws {
        try await addEndedRule()
        await backend.refuseDeleting(["ended"])
        try store.add(domainRule(.allow, "b.example", id: "before"))
        _ = try store.removeExpiredRules()
        await store.flushRemote()
        #expect(await backend.configuration.policy.rules.map(\.id).sorted() == ["before", "ended"])
        #expect(graph.history.said == nil)
        _ = try store.removeExpiredRules()
        try store.add(domainRule(.allow, "c.example", id: "after"))
        await store.flushRemote()
        #expect(await backend.configuration.policy.rules.map(\.id).sorted() == ["after", "before", "ended"])
    }

    @Test("a profile whose deletion was refused stays on")
    func profileStaysOn() async throws {
        try repository.addProfile(Profile(id: "p", name: "Travel"))
        try repository.addProfile(Profile(id: "q", name: "Home"))
        repository.activeProfileID = "p"
        await store.flushRemote()
        try await refused { try repository.deleteProfile("p", deleteRules: true) }
        #expect(repository.activeProfileID == "p")
        #expect(await backend.activeProfileID == "p")
        repository.activeProfileID = "q"
        try repository.deleteProfile("p", deleteRules: true)
        await store.flushRemote()
        #expect(await backend.activeProfileID == "q", "a choice of the person is sent")
    }

    @Test("undo after a refusal changes nothing, and does not bring the refused change back")
    func undoAfterARefusal() async throws {
        let group = try repository.addGroup(name: "My Ads", isBlocklist: true)
        try repository.add(domainRule(.allow, "a.example", id: "r"), approved: false)
        await save()
        let (before, notes) = (repository.policy, repository.notes)
        for edit in [{ try repository.deleteGroup(group.id, deleteRules: true) }, { try repository.setEnabled(false, ruleIDs: ["r"]) }] {
            try await refused { try graph.history.perform("Edit", edit) }
            for step in [graph.history.undo, graph.history.redo] {
                step()
                await store.flushRemote()
                #expect(repository.policy.rules == before.rules)
                #expect(repository.groups == before.groups)
                #expect(repository.ruleMetadata == notes.ruleMetadata)
                #expect(repository.groupMetadata == notes.groupMetadata)
            }
        }
    }

    // MARK: restored files

    private func fileWithOtherSettings() throws -> Data {
        let origin = makeStore()
        try origin.add(domainRule(.allow, "example.org", id: "rule-a"))
        origin.settings.alert.timeoutSeconds = 99
        origin.settings.monitor.recordHistory = !AppSettings().monitor.recordHistory
        return try origin.repository.exportBackup()
    }

    @Test("a restore the service refuses leaves the settings alone too, here and in the service")
    func refusedRestoreLeavesTheSettings() async throws {
        let file = try fileWithOtherSettings()
        let before = store.settings
        try await refused { try repository.importBackup(file, chosenFile: true) }
        #expect(store.settings == before)
        await store.pushSettingsNow()
        #expect(try await savedSettings().settings == before)
        try repository.importBackup(file, chosenFile: true)
        await save()
        #expect(store.settings.alert.timeoutSeconds == 99, "one that is taken brings them")
        #expect(try await savedSettings().settings.alert.timeoutSeconds == 99)
    }

    @Test("a setting changed while a refused restore was on the way stays as the person set it")
    func otherSettingsStay() async throws {
        let file = try fileWithOtherSettings()
        let before = store.settings
        await backend.holdNext(.snapshot)
        await backend.bump()
        try repository.importBackup(file, chosenFile: true)
        let sending = Task { await store.flushRemote() }
        while await !backend.isHolding(.snapshot) { try await Task.sleep(for: .milliseconds(1)) }
        store.settings.general.blockAllTraffic = true
        store.settings.alert.timeoutSeconds = 42
        store.settings.alert.alwaysShowPortDetails.toggle()
        await backend.deliver(.snapshot)
        await sending.value
        #expect(store.lastChangeFailed)
        var expected = before
        expected.general.blockAllTraffic = true
        expected.alert.timeoutSeconds = 42
        expected.alert.alwaysShowPortDetails.toggle()
        #expect(store.settings == expected)
        await store.pushSettingsNow()
        #expect(try await savedSettings().settings == expected)
    }

    @Test("a setting is saved at once while an edit still waits for its answer")
    func settingsDoNotWaitForEdits() async throws {
        await backend.holdNext(.apply)
        try repository.add(domainRule(.allow, "a.example", id: "r"))
        while await !backend.isHolding(.apply) { try await Task.sleep(for: .milliseconds(1)) }
        store.settings.general.blockAllTraffic = true
        await store.pushSettingsNow()
        #expect(try await savedSettings().settings.general.blockAllTraffic)
        await backend.deliver(.apply)
        await store.flushRemote()
        #expect(!store.lastChangeFailed)
    }

    // MARK: no answer

    @Test("an edit whose answer never came is kept with its notes when the service has it, and taken back when not")
    func unansweredEdit() async throws {
        await backend.loseNextAnswer(.changeMade)
        try repository.add(domainRule(.allow, "a.example", id: "made"), approved: false)
        await store.flushRemote()
        #expect(repository.rule("made") != nil)
        #expect(repository.ruleMetadata["made"]?.approved == false, "it still waits for a look")
        await backend.loseNextAnswer(.changeNotMade)
        try repository.delete(ruleIDs: ["made"])
        await store.flushRemote()
        #expect(repository.rule("made") != nil)
        #expect(repository.ruleMetadata["made"]?.approved == false)
    }

    @Test("when the rules cannot be read after a refusal, the next look at the service repairs the page")
    func failedReadIsRepeated() async throws {
        let group = try repository.addGroup(name: "Work")
        await save()
        await backend.loseNextAnswer(.changeNotMade)
        await backend.failReads(1)
        try repository.deleteGroup(group.id, deleteRules: true)
        await store.flushRemote()
        #expect(repository.groups.isEmpty)
        await store.pushSettingsNow()
        await store.mirror.poll()
        #expect(repository.groupName(group.id) == "Work")
        await store.pushSettingsNow()
        #expect(try await savedSettings().groups[group.id]?.name == "Work")
    }

    @Test("an edit that was not sent before the connection dropped keeps nothing written down")
    func droppedConnection() async throws {
        let group = try repository.addGroup(name: "Work")
        await store.flushRemote()
        try repository.deleteGroup(group.id, deleteRules: true)
        store.mirror.suspendRemote()
        await store.attach(backend)
        #expect(repository.groupName(group.id) == "Work")
    }

    // MARK: the lists that come with the app

    private func shipped(_ names: String) throws -> URL {
        let folder = try scratch.directory()
        for item in BuiltInBlocklists.catalogue { try Data(names.utf8).write(to: folder.appendingPathComponent(item.id + ".txt")) }
        return folder
    }

    @Test("a newer shipped file the service refused once is taken over at the next start")
    func refusedRefreshIsTriedAgain() async throws {
        let group = try repository.installBuiltIn(BuiltInBlocklists.catalogue[0], from: shipped("a.example\n"))
        await store.flushRemote()
        let newer = try shipped("a.example\nb.example\n")
        try await refused { try repository.refreshBuiltInBlocklists(from: newer) }
        #expect(repository.groupMetadata[group.id]?.shippedNames == ["a.example"])
        try repository.refreshBuiltInBlocklists(from: newer)
        await store.flushRemote()
        let held = await backend.configuration.policy.rules.filter { $0.groupID == group.id }.compactMap { $0.destination?.value }.sorted()
        #expect(held == ["a.example", "b.example"])
        #expect(repository.groupMetadata[group.id]?.shippedNames == ["a.example", "b.example"])
    }

    @Test("shipped lists the service refused once are installed at the next start, and only then count as installed")
    func refusedInstallIsTriedAgain() async throws {
        let folder = try shipped("a.example\n")
        try await refused { graph.lifecycle.installBuiltInBlocklistsOnce(from: folder) }
        #expect(store.blocklists.isEmpty)
        #expect(!store.settings.general.builtInBlocklistsInstalled)
        graph.lifecycle.installBuiltInBlocklistsOnce(from: folder)
        await store.flushRemote()
        #expect(store.blocklists.count == BuiltInBlocklists.catalogue.count)
        #expect(store.settings.general.builtInBlocklistsInstalled)
    }
}
