import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What a save of the settings that failed leaves behind: what the page says, and the names and notes that are sent again.
extension ConfigurationMirrorTests {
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
    @Test("the line that the service did not answer goes when it answers again", arguments: [true, false])
    func theLineAboutALostAnswerGoes(pollIsLost: Bool) async {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore(ManualClock())
        await store.attach(backend)
        await backend.setRule(domainRule(.deny, "elsewhere.example.com", id: "elsewhere"))
        if pollIsLost { await backend.losePolls(1) } else { await backend.failReads(1) }
        await store.poll()
        #expect(store.syncMessage != nil && store.rules.isEmpty)
        await store.poll()
        #expect(store.syncMessage == nil && store.rules.map(\.id) == ["elsewhere"])
    }

    @Test("a refused change is still told about after an answer was lost")
    func aRefusedChangeIsStillToldAboutAfterALostAnswer() async {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore(ManualClock())
        await store.attach(backend)
        await backend.setRefuse(.storageFailure)
        store.mirror.requestActiveProfile("work")
        await store.flushRemote()
        let problem = store.syncMessage
        await backend.losePolls(2)
        await store.poll()
        await store.poll()
        #expect(problem != nil && store.syncMessage != problem)
        await store.poll()
        #expect(store.syncMessage == problem)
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
