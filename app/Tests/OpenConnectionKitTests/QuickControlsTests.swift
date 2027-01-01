@testable import OpenConnectionKit
import PolicyCore
import PolicyWire
import Foundation
import PortsTestSupport
import Testing

/// The quick controls of the toolbar, the menu and the Control Center: one state shared with the settings.
@MainActor struct QuickControlsTests {
    /// Pins invariants.md U21: the banner follows `blockAllTraffic`, which the toolbar, the menu and the setting share.
    @Test("Block All Traffic is one setting shared by the toolbar, the menu and the settings")
    func blockAllTrafficIsOneSettingSharedByTheToolbarAndTheMenu() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        #expect(!model.controls.blockAllTraffic)
        #expect(!model.store.settings.general.blockAllTraffic)
        model.controls.blockAllTraffic = true
        #expect(model.store.settings.general.blockAllTraffic)
        model.store.settings.general.blockAllTraffic = false
        #expect(!model.controls.blockAllTraffic, "the setting and the switch are one state")
    }

    /// Below the strip "your rules are not applied" the Blocking page said that every site on the lists is blocked.
    @Test("the lists are said to block only while something blocks")
    func listsApplyOnlyWhileSomethingBlocks() async {
        let graph = AppGraph.testing()
        let controls = graph.controls
        controls.filterRuns = { true }
        #expect(controls.protection == .noService && !controls.listsApply)
        controls.operationMode = .silentDeny
        #expect(controls.isHeldClosed && controls.listsApply, "the filter keeps everything blocked by itself")
        controls.operationMode = .interactive

        let backend = FakeBackend()
        func say(filter: Bool, proxy: Bool) async {
            await backend.setVerification(
                FilterVerificationStatus(
                    enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: filter, dnsProxyConnected: proxy))
            await graph.store.mirror.refreshStatus()
        }
        await graph.store.attach(backend)
        await say(filter: true, proxy: true)
        #expect(controls.listsApply)
        await say(filter: true, proxy: false)
        #expect(controls.listsApply, "the filter still checks; the page says that some sites get through")
        await say(filter: false, proxy: true)
        #expect(!controls.listsApply)
        await say(filter: true, proxy: true)
        controls.filterEnabled = false
        #expect(!controls.listsApply)
    }

    @Test("a filter that keeps blocking without its service says so and can be switched off")
    func aFilterThatKeepsBlockingCanBeSwitchedOff() async {
        let model = AppGraph.testing()
        var runs = true
        model.controls.filterRuns = { runs }
        model.controls.switchFilterOff = { runs = false }
        #expect(model.controls.protection == .noService)
        #expect(!model.controls.isHeldClosed, "nothing was blocked")
        model.controls.operationMode = .silentDeny
        #expect(model.controls.isHeldClosed)
        #expect(model.controls.protectionDetail != ProtectionState.noService.detail)
        #expect(model.home.headline == "Every new connection is blocked")
        model.controls.filterEnabled = false
        #expect(!model.controls.isHeldClosed, "a protection that is off keeps nothing blocked")
        model.controls.blockAllTraffic = true
        #expect(model.controls.isHeldClosed && !model.controls.canSwitch)
        await model.controls.letEverythingThrough()
        #expect(!model.controls.isHeldClosed)
        #expect(model.home.headline == "Your Mac is not protected")
    }

    /// The filter goes by "Block the connection" while protection is on, and lets everything through without the service otherwise.
    @Test(
        "without the service everything is blocked only when that was chosen for connections nobody can decide",
        arguments: [
            (FilterFailMode.denyAll, true, true), (.denyAll, false, false), (.denyOnOverload, true, false), (.allow, true, false)
        ])
    func blockingWithoutADecisionIsSaid(mode: FilterFailMode, isOn: Bool, isBlocked: Bool) async {
        let graph = AppGraph.testing()
        var runs = true
        graph.controls.filterRuns = { runs }
        graph.controls.switchFilterOff = { runs = false }
        graph.store.settings.general.filterFailMode = mode
        graph.controls.filterEnabled = isOn
        #expect(graph.controls.isHeldClosed == isBlocked)
        #expect((graph.home.headline == "Every new connection is blocked") == isBlocked)
        await graph.controls.letEverythingThrough()
        #expect(!graph.controls.isHeldClosed, "with the filter off nothing blocks")
    }

    @Test("the questions are closed only when apps really stop asking")
    func questionsStayWhenAppsGoOnAsking() throws {
        let graph = AppGraph.testing()
        graph.controls.activateProfile(try graph.profiles.create(name: "Work").id)
        graph.alerts.enqueue(sampleRequest())
        graph.store.settings.security.allowRuleEditing = false
        #expect(graph.controls.stopAsking(.silentDeny, closing: graph.alerts) != nil, "the mode of a profile is locked with the rules")
        #expect(graph.controls.operationMode == .interactive && graph.alerts.queue.pending.count == 1)
        graph.store.settings.security.allowRuleEditing = true
        #expect(graph.controls.stopAsking(.silentDeny, closing: graph.alerts) == nil)
        #expect(graph.controls.operationMode == .silentDeny && graph.alerts.queue.pending.isEmpty)
    }

    @Test("the questions come back when the service refuses to stop asking")
    func questionsComeBackWhenStoppingIsRefused() async {
        let backend = FakeBackend()
        let graph = AppGraph.testing()
        await graph.store.attach(backend)
        graph.alerts.context.source = FakeSource([sampleRequest()])
        await graph.alerts.refresh()
        // Another program changed something meanwhile, so the service takes no change made on the older state.
        await backend.goBack(to: 7, rules: [])
        #expect(graph.controls.stopAsking(.silentDeny, closing: graph.alerts) == nil)
        #expect(graph.alerts.queue.pending.isEmpty)
        await graph.store.mirror.flushRemote()
        #expect(graph.controls.operationMode == .interactive, "apps go on asking")
        await until("the question is back") { graph.alerts.queue.pending.count == 1 }
    }

    @Test("a question that came in late comes back too, and only when stopping was refused", arguments: [true, false])
    func aLateQuestionComesBackOnlyWhenStoppingIsRefused(isRefused: Bool) async {
        let backend = FakeBackend()
        let graph = AppGraph.testing()
        await graph.store.attach(backend)
        // The service hands a question it held back over once: no later read lists it.
        graph.alerts.context.source = FakeSource([])
        graph.alerts.enqueue(sampleRequest().turnedLate())
        if isRefused { await backend.goBack(to: 7, rules: []) }
        // After a refusal the rules are read again, and the questions are looked at before that answer is here.
        if isRefused { await backend.holdNext(.snapshot) }
        #expect(graph.controls.stopAsking(.silentDeny, closing: graph.alerts) == nil)
        let sending = Task { await graph.store.mirror.flushRemote() }
        if isRefused {
            while await !backend.isHolding(.snapshot) { try? await Task.sleep(for: .milliseconds(1)) }
            await graph.alerts.refresh()
            await backend.deliver(.snapshot)
        }
        await sending.value
        // Taken or not: a change refused afterwards has nothing to do with the asking.
        if !isRefused {
            await backend.goBack(to: 7, rules: [])
            graph.controls.operationMode = .silentAllow
            await graph.store.mirror.flushRemote()
            #expect(graph.controls.notice != nil)
        }
        if isRefused { await until("the late question is back") { graph.alerts.queue.pending.count == 1 } }
        #expect(graph.alerts.queue.pending.count == (isRefused ? 1 : 0))
    }

    @Test("what happens to new apps is locked with the rules while a profile is on, and a refusal goes with the next choice that counts")
    func theModeOfAProfileIsLockedWithTheRules() throws {
        let graph = AppGraph.testing()
        graph.store.settings.security.allowRuleEditing = false
        #expect(graph.controls.canChooseMode, "no profile is on")
        graph.store.settings.security.allowRuleEditing = true
        graph.controls.activateProfile(try graph.profiles.create(name: "Work").id)
        #expect(graph.controls.canChooseMode)
        graph.store.settings.security.allowRuleEditing = false
        #expect(!graph.controls.canChooseMode)
        graph.controls.operationMode = .silentAllow
        #expect(graph.controls.operationMode == .interactive && graph.controls.notice != nil)
        graph.store.settings.security.allowRuleEditing = true
        graph.controls.operationMode = .silentAllow
        #expect(graph.controls.operationMode == .silentAllow && graph.controls.notice == nil)
    }

    @Test("protection that is switched off for a while says when it is on again")
    func aPauseSaysWhenItEnds() {
        let clock = ManualClock()
        let graph = AppGraph.testing(clock: clock)
        let controls = graph.controls
        controls.pause(.quarterHour)
        #expect(!controls.filterEnabled)
        #expect(controls.resumesAt == clock.now().addingTimeInterval(900))
        #expect(graph.home.explanation.contains(clock.now().addingTimeInterval(900).formatted(date: .omitted, time: .shortened)), "the panel says when")
        controls.filterEnabled = true
        #expect(controls.resumesAt == nil && graph.store.settings.general.filterResumesAt == nil, "switched on early, the end is forgotten")
    }

    @Test("switching protection off lets everything through, and blocking everything switches protection on")
    func offAndBlockEverythingExcludeEachOther() {
        let graph = AppGraph.testing()
        let controls = graph.controls
        controls.blockAllTraffic = true
        controls.pause(.hour)
        #expect(!controls.filterEnabled && !controls.blockAllTraffic, "off means off")
        controls.blockAllTraffic = true
        #expect(controls.filterEnabled && graph.store.settings.general.filterResumesAt == nil)
        controls.blockAllTraffic = false
        #expect(controls.filterEnabled)
    }

    /// Protection looked off, or everything blocked, although the service had refused it.
    @Test("a switch the service refuses goes back, and says why in the window and in the panel")
    func aRefusedSwitchGoesBack() async throws {
        let backend = FakeBackend()
        let graph = AppGraph.testing()
        await graph.store.attach(backend)
        await graph.store.pushSettingsNow()
        await backend.refuseSettings(.unauthorized)
        graph.controls.filterEnabled = false
        await graph.store.pushSettingsNow()
        #expect(graph.controls.filterEnabled)
        let why = try #require(graph.controls.notice)
        #expect(why.hasPrefix("Settings were not saved") && graph.history.said?.text == why)
        await backend.refuseSettings(nil)
        graph.controls.blockAllTraffic = true
        await graph.store.pushSettingsNow()
        #expect(graph.controls.blockAllTraffic && graph.controls.notice == nil, "the next change goes through")
    }

    /// The choice jumped back, and the general mode had changed unseen.
    @Test("while a profile is on, what happens to new apps is chosen for that profile")
    func theModeBelongsToTheActiveProfile() async throws {
        let backend = FakeBackend()
        let graph = AppGraph.testing()
        await graph.store.attach(backend)
        let work = try graph.profiles.create(name: "Work", mode: .silentAllow)
        try graph.profiles.activate(work.id)
        await graph.store.flushRemote()
        graph.controls.operationMode = .silentDeny
        #expect(graph.controls.operationMode == .silentDeny, "at once")
        await graph.store.flushRemote()
        #expect(graph.controls.operationMode == .silentDeny && graph.store.profiles.first?.mode == .silentDeny)
        try graph.profiles.activate(nil)
        await graph.store.flushRemote()
        #expect(graph.controls.operationMode == .interactive, "the general one is as it was")
    }

    @Test("the service, which ends a pause, hears of it and of its end")
    func thePauseReachesTheService() async throws {
        let clock = ManualClock()
        let backend = FakeBackend()
        let graph = AppGraph.testing(clock: clock)
        await graph.store.attach(backend)
        graph.controls.pause(.quarterHour)
        await graph.store.pushSettingsNow()
        let settings = ServiceSettings(json: try await backend.settingsSnapshot().data)
        #expect(!settings.filterEnabled)
        #expect(settings.filterResumesAt == clock.now().addingTimeInterval(900))
    }

    @Test("switched off by the switch, protection stays off; a pause taken back does too")
    func withoutAnEndItStaysOff() {
        let clock = ManualClock()
        let controls = AppGraph.testing(clock: clock).controls
        controls.filterEnabled = false
        #expect(controls.resumesAt == nil)
        controls.pause(.hour)
        controls.pause(nil)
        #expect(controls.resumesAt == nil && !controls.filterEnabled)
    }

    @Test("until morning is the next eight o'clock")
    func untilMorning() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Zurich"))
        func at(_ day: Int, _ hour: Int) throws -> Date { try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))) }
        #expect(ProtectionPause.morning.end(from: try at(30, 22), calendar: calendar) == (try at(31, 8)))
        #expect(ProtectionPause.morning.end(from: try at(30, 2), calendar: calendar) == (try at(30, 8)))
    }

    @Test("the tiles drive the same state as the settings")
    func tilesDriveTheSameStateAsTheSettings() throws {
        let model = AppGraph.testing()
        let c = ProfileController(store: model.store)
        let p = try c.create(name: "Home", mode: .silentAllow)
        model.controls.activateProfile(p.id)
        #expect(model.controls.activeProfileName == "Home")
        #expect(model.controls.operationMode == .silentAllow)
        model.controls.operationMode = .silentDeny
        #expect(model.store.mode == .silentDeny)
        model.controls.filterEnabled = false
        #expect(!model.store.settings.general.filterEnabled)
        model.store.settings.security.allowProfileSwitching = false
        model.controls.activateProfile(nil)
        #expect(model.controls.notice != nil, "a locked profile switch is reported, not ignored")
        #expect(model.store.activeProfileID == p.id)
    }
}
