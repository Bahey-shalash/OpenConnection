import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The revision the app holds is the one of the rules on screen, also when other writers and overlapping reloads come in between.
extension ConfigurationMirrorTests {
    @Test("a rule made elsewhere while a setting is saved appears")
    func aRuleMadeElsewhereWhileASettingIsSavedAppears() async {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore(ManualClock())
        await store.attach(backend)
        await backend.setRule(domainRule(.deny, "elsewhere.example.com", id: "elsewhere"))
        store.settings.alert.timeoutSeconds = 77
        await store.pushSettingsNow()
        #expect(store.rules.map(\.id) == ["elsewhere"])
        #expect(await backend.revision == store.knownRevision)
    }

    @Test("the answer of an older reload that arrives late is dropped")
    func theAnswerOfAnOlderReloadThatArrivesLateIsDropped() async {
        let backend = FakeBackend(rules: [domainRule(.deny, "new.example.com", id: "new")])
        await backend.setPush(false)
        await backend.bump()
        let store = makeStore(ManualClock())
        await store.attach(backend)
        await backend.goBack(to: 1, rules: [])
        await store.mirror.reloadConfiguration()
        #expect(store.rules.map(\.id) == ["new"])
        #expect(store.knownRevision == 2)
    }

    @Test("a rule made before the subscription stands appears without a poll")
    func aRuleMadeBeforeTheSubscriptionStandsAppears() async {
        let backend = FakeBackend()
        await backend.makeRuleBeforeSubscription(domainRule(.deny, "elsewhere.example.com", id: "elsewhere"))
        let store = makeStore(ManualClock())
        await store.attach(backend)
        #expect(store.rules.map(\.id) == ["elsewhere"])
        #expect(await backend.revision == store.knownRevision)
    }

    @Test("a hint that arrives while the app's own change is on the way is not lost")
    func aHintThatArrivesWhileAChangeIsOnTheWayIsNotLost() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = makeStore(clock)
        await store.attach(backend)
        // Attaching a service without settings schedules the first save. Let it happen before the case starts.
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("the first settings are saved") { !store.mirror.isSending }
        await backend.holdNext(.apply)
        try store.add(domainRule(.deny, "mine.example.com", id: "mine"))
        try await untilHeld(.apply, by: backend)
        // The service has our rule. Another writer adds one, and the hint overtakes the answer to our change.
        await backend.setRule(domainRule(.deny, "elsewhere.example.com", id: "elsewhere"))
        await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.configuration]))
        // Two sleep now: the settings save that the added rule scheduled, and the check the hint asked for.
        await clock.waitForSleepers(2)
        clock.advance(by: 0.3)
        // Real time for the check to run while the answer is still out. A slower machine can only make this case easier to pass.
        try await Task.sleep(for: .milliseconds(100))
        await backend.deliver(.apply)
        await until("the other writer's rule appears", limit: 20) { store.rule("elsewhere") != nil }
        #expect(await backend.revision == store.knownRevision)
    }

    @Test("what the service changes in a restored configuration appears")
    func whatTheServiceChangesInARestoredConfigurationAppears() async throws {
        let backend = FakeBackend()
        let store = await settled(backend, ManualClock())
        var live = domainRule(.allow, "a.example.com", id: "a")
        live.lifetime = Lifetime(.untilLogout, token: "audit-session:100001")
        await backend.holdNext(.apply)
        try store.replace(with: Policy(rules: [live]))
        try await untilHeld(.apply, by: backend)
        // The service ended the rule before it saved it, and the answer carries the revision of that.
        live.lifetime?.token = "ended"
        await backend.goBack(to: await backend.revision, rules: [live])
        await backend.deliver(.apply)
        await store.flushRemote()
        #expect(store.rule("a")?.lifetime?.token == "ended")
        #expect(await backend.revision == store.knownRevision)
    }

    private func untilHeld(_ reply: FakeBackend.HeldReply, by backend: FakeBackend) async throws {
        while await !backend.isHolding(reply) { try await Task.sleep(for: .milliseconds(1)) }
    }
    /// A store on a backend that pushes nothing by itself, with the first save of settings behind it.
    private func settled(_ backend: FakeBackend, _ clock: ManualClock) async -> RuleStore {
        await backend.setPush(false)
        let store = makeStore(clock)
        await store.attach(backend)
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("the first settings are saved") { !store.mirror.isSending }
        return store
    }
    private func settings(timeout: Int) throws -> Data {
        var settings = AppSettings()
        settings.alert.timeoutSeconds = timeout
        return try SettingsEnvelope(settings: settings, groups: [:], rules: [:]).encoded()
    }

    @Test("a settings hint that arrives while the app's own save is on the way is not lost")
    func aSettingsHintThatArrivesWhileASaveIsOnTheWayIsNotLost() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        await backend.holdNext(.settingsSave)
        store.settings.alert.timeoutSeconds = 45
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        try await untilHeld(.settingsSave, by: backend)
        // The service has our settings. Another writer changes them, and the hint overtakes the answer to our save.
        await backend.storeSettings(try settings(timeout: 22))
        let hint = Task { await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.settings])) }
        await until("the hint is taken in") { store.mirror.lastPushSequence == 1 }
        await backend.deliver(.settingsSave)
        await hint.value
        #expect(store.settings.alert.timeoutSeconds == 22)
    }

    @Test("a setting changed while another one is being saved is saved too")
    func aSettingChangedWhileAnotherIsBeingSavedIsSavedToo() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        await backend.holdNext(.settingsSave)
        store.settings.alert.timeoutSeconds = 45
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        try await untilHeld(.settingsSave, by: backend)
        store.settings.general.blockAllTraffic = true
        await backend.deliver(.settingsSave)
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("both changes are saved") { !store.mirror.isSending }
        let saved = try await SettingsEnvelope.decode(backend.settingsData).settings
        #expect(saved.general.blockAllTraffic && saved.alert.timeoutSeconds == 45)
        #expect(store.settings.general.blockAllTraffic)
        #expect(store.syncMessage == nil)
    }

    @Test("settings are still saved with more rules than the service's settings object can note one by one")
    func settingsAreSavedWithThousandsOfRules() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        let rules = (0..<3_000).map { Rule(id: UUID().uuidString, action: .deny, destination: Destination(.host, "\($0).example")) }
        for (place, rule) in rules.enumerated() {
            store.repository.ruleMetadata[rule.id] = RuleMetadata(createdAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(place)), approved: place > 0)
        }
        store.repository.policy.rules.append(contentsOf: rules)
        store.settings.general.blockAllTraffic = true
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("the change is sent") { !store.mirror.isSending }
        let saved = try await SettingsEnvelope.decode(backend.settingsData)
        #expect(saved.settings.general.blockAllTraffic)
        #expect(store.syncMessage == nil)
        #expect(store.settings.general.blockAllTraffic)
        #expect(saved.rules[rules[0].id]?.approved == false, "what still waits for a look is noted first")
        #expect(saved.rules[rules[2_999].id] != nil, "then the latest")
        #expect(saved.rules[rules[1].id] == nil)
        let room = await ConfigurationWire.maximumSettingsBytes - backend.settingsData.count
        #expect(room >= 16 * 1024, "a longer setting written by another client still fits")
    }

    @Test("settings saved before the subscription stands appear without a poll and are not seeded over", arguments: [false, true])
    func settingsSavedBeforeTheSubscriptionStandsAppear(serviceStartsEmpty: Bool) async throws {
        let backend = FakeBackend()
        if !serviceStartsEmpty { await backend.storeSettings(try settings(timeout: 11)) }
        await backend.saveSettingsBeforeSubscription(try settings(timeout: 22))
        let clock = ManualClock()
        let store = makeStore(clock)
        await store.attach(backend)
        #expect(store.settings.alert.timeoutSeconds == 22)
        #expect(store.mirror.settingsSync.task == nil, "nothing is sent over the other writer's settings")
    }

    @Test("a profile chosen before the subscription stands appears without a poll")
    func aProfileChosenBeforeTheSubscriptionStandsAppears() async {
        let backend = FakeBackend(profiles: [Profile(id: "cafe", name: "Café", mode: .silentDeny, priority: 0, networks: [])])
        await backend.chooseProfileBeforeSubscription("cafe")
        let store = makeStore(ManualClock())
        await store.attach(backend)
        #expect(store.activeProfileID == "cafe")
        #expect(store.mirror.status.activeProfileState?.profileID == "cafe")
        #expect(store.mode == .silentDeny)
    }

    @Test("a rule added while a reload awaits its answer stays on screen")
    func aRuleAddedWhileAReloadAwaitsItsAnswerStaysOnScreen() async throws {
        let backend = FakeBackend()
        let store = await settled(backend, ManualClock())
        await backend.holdNext(.snapshot)
        let reload = Task { await store.mirror.reloadConfiguration() }
        try await untilHeld(.snapshot, by: backend)
        await backend.holdNext(.apply)
        try store.add(domainRule(.deny, "mine.example.com", id: "mine"))
        try await untilHeld(.apply, by: backend)
        await backend.deliver(.snapshot)
        await reload.value
        #expect(store.rules.map(\.id) == ["mine"], "while the change is on the way")
        await backend.deliver(.apply)
        await store.flushRemote()
        await store.poll()
        #expect(store.rules.map(\.id) == ["mine"], "after the service accepted it")
        #expect(await backend.configuration.policy.rules.map(\.id) == ["mine"])
    }

    @Test("a rule added while a refused change is read again stays on screen")
    func aRuleAddedWhileARefusedChangeIsReadAgainStaysOnScreen() async throws {
        let backend = FakeBackend()
        let store = await settled(backend, ManualClock())
        await backend.setRule(domainRule(.deny, "elsewhere.example.com", id: "elsewhere"))
        await backend.holdNext(.snapshot)
        try store.add(domainRule(.deny, "refused.example.com", id: "refused"))
        try await untilHeld(.snapshot, by: backend)
        try store.add(domainRule(.deny, "second.example.com", id: "second"))
        await backend.deliver(.snapshot)
        await store.flushRemote()
        #expect(await backend.configuration.policy.rules.map(\.id) == ["elsewhere", "second"])
        #expect(store.rules.map(\.id) == ["elsewhere", "second"])
    }

    @Test("a late settings answer does not put back what was saved meanwhile")
    func aLateSettingsAnswerDoesNotPutBackWhatWasSavedMeanwhile() async throws {
        let backend = FakeBackend()
        let store = await settled(backend, ManualClock())
        await backend.storeSettings(try settings(timeout: 22))
        await backend.holdNext(.settingsRead)
        let hint = Task { await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.settings])) }
        try await untilHeld(.settingsRead, by: backend)
        await store.pushSettingsNow()  // refused, so the other writer's settings are loaded
        store.settings.alert.timeoutSeconds = 45
        await store.pushSettingsNow()
        await backend.deliver(.settingsRead)
        await hint.value
        #expect(store.settings.alert.timeoutSeconds == 45)
    }

    @Test("a setting changed while the service's settings are read is not overwritten in silence")
    func aSettingChangedWhileTheServicesSettingsAreReadIsNotOverwrittenInSilence() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        await backend.storeSettings(try settings(timeout: 22))
        await backend.holdNext(.settingsRead)
        let hint = Task { await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.settings])) }
        try await untilHeld(.settingsRead, by: backend)
        store.settings.alert.timeoutSeconds = 45
        await backend.deliver(.settingsRead)
        await hint.value
        #expect(store.settings.alert.timeoutSeconds == 45, "the edit waits for its save")
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("the save is answered") { !store.mirror.isSending }
        #expect(store.settings.alert.timeoutSeconds == 22, "the other writer was first")
        #expect(store.syncMessage != nil, "and the user is told")
    }

    @Test("the name of a list whose save failed is saved once the service answers again", arguments: [ServiceReplyError.storageFailure, nil])
    func theNameOfAListWhoseSaveFailedIsSavedLater(refusal: ServiceReplyError?) async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        if let refusal { await backend.refuseSettings(refusal) } else { await backend.storeSettings(try settings(timeout: 22)) }
        let list = try store.importBlocklist(Data("ads.example.com".utf8), name: "Ads").group.id
        await store.flushRemote()
        await store.pushSettingsNow()
        #expect(try await SettingsEnvelope.decode(backend.settingsData).groups[list] == nil)
        let problem = try #require(store.syncMessage)
        await backend.refuseSettings(nil)
        await store.poll()
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("the name is sent") { !store.mirror.isSending }
        #expect(try await SettingsEnvelope.decode(backend.settingsData).groups[list]?.name == "Ads")
        #expect(store.syncMessage == (refusal == nil ? problem : nil), "everything is saved now, or another writer's settings came")
        #expect(store.groupName(list) == "Ads")
    }

    @Test("the line that settings were not saved goes when they are saved")
    func theLineAboutUnsavedSettingsGoes() async throws {
        let backend = FakeBackend()
        let store = await settled(backend, ManualClock())
        await backend.refuseSettings(.storageFailure)
        store.settings.alert.timeoutSeconds = 45
        await store.pushSettingsNow()
        #expect(store.syncMessage != nil && store.settings.alert.timeoutSeconds != 45)
        await backend.refuseSettings(nil)
        store.settings.alert.timeoutSeconds = 45
        await store.pushSettingsNow()
        #expect(store.syncMessage == nil && store.settings.alert.timeoutSeconds == 45)
    }

    @Test("the name of a list that the connection was lost over is saved once the service is back")
    func theNameOfAListIsSavedAfterTheConnectionWasLost() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        let list = try store.importBlocklist(Data("ads.example.com".utf8), name: "Ads").group.id
        await store.flushRemote()
        store.suspendRemote()
        await store.attach(backend)
        await sendNames(store, clock)
        #expect(try await SettingsEnvelope.decode(backend.settingsData).groups[list]?.name == "Ads")
    }

    @Test("a setting that went back stays told about when only the names are saved later")
    func aSettingThatWentBackStaysToldAbout() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        await backend.refuseSettings(.storageFailure)
        store.settings.alert.timeoutSeconds = 45
        await store.pushSettingsNow()
        let problem = try #require(store.syncMessage)
        await backend.refuseSettings(nil)
        await sendNames(store, clock)
        #expect(store.syncMessage == problem && store.settings.alert.timeoutSeconds != 45)
    }

    @Test("a setting changed while the names are sent again never goes back unannounced")
    func aSettingChangedWhileTheNamesAreSentAgainIsNotLostInSilence() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        await backend.refuseSettings(.storageFailure)
        try store.importBlocklist(Data("ads.example.com".utf8), name: "Ads")
        await store.flushRemote()
        await store.pushSettingsNow()
        await backend.refuseSettings(nil)
        await store.poll()
        // Another writer is faster than the second try, and the person changes a setting while the app reads what that one wrote.
        await backend.storeSettings(try settings(timeout: 22))
        await backend.holdNext(.settingsRead)
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        try await untilHeld(.settingsRead, by: backend)
        store.settings.general.blockAllTraffic = true
        await backend.deliver(.settingsRead)
        await until("the second try is over") { !store.mirror.settingsSync.pushInFlight }
        #expect(store.settings.general.blockAllTraffic, "it waits for its own save")
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("its save is answered") { !store.mirror.isSending }
        #expect(!store.settings.general.blockAllTraffic && store.settings.alert.timeoutSeconds == 22)
        #expect(store.syncMessage == "Settings changed elsewhere; the service's copy was loaded.")
    }

    @Test("names that cannot be saved are tried again less and less often")
    func namesAreTriedAgainLessAndLessOften() async throws {
        let backend = FakeBackend()
        let clock = ManualClock()
        let store = await settled(backend, clock)
        await backend.refuseSettings(.storageFailure)
        let list = try store.importBlocklist(Data("ads.example.com".utf8), name: "Ads").group.id
        await store.flushRemote()
        await store.pushSettingsNow()
        var tries = 0
        for _ in 0..<100 {
            if await sendNames(store, clock) { tries += 1 }
            clock.advance(by: 11.6)
        }
        #expect((3...10).contains(tries), "in twenty minutes")
        await backend.refuseSettings(nil)
        clock.advance(by: 600)
        await sendNames(store, clock)
        #expect(try await SettingsEnvelope.decode(backend.settingsData).groups[list]?.name == "Ads")
    }
    /// One poll, and the save it starts. Says whether there was one.
    @discardableResult private func sendNames(_ store: RuleStore, _ clock: ManualClock) async -> Bool {
        await store.poll()
        guard store.mirror.isSending else { return false }
        await clock.waitForSleepers()
        clock.advance(by: 0.4)
        await until("the names are sent") { !store.mirror.isSending }
        return true
    }
}
