import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The person's side of the automation mode: what needs a confirmation, when access ends, and what no file can bring along.
@MainActor struct ProgramAccessModelTests {
    /// Counts the sheets and gives one answer.
    private actor Sheet: AdminAuthorizing {
        private var answer = true
        private(set) var shown = 0
        func refuse() { answer = false }
        func accept() { answer = true }
        func authorize(reason: String) async -> Bool {
            shown += 1
            return answer
        }
    }
    private let clock = ManualClock()
    private let sheet = Sheet()
    private let backend = FakeBackend()

    private func connected() async -> (RuleStore, ProgramAccessModel) {
        await backend.setPush(false)
        let store = makeStore(clock)
        await store.attach(backend)
        return (store, ProgramAccessModel(settings: store.settingsStore, mirror: store.mirror, authorizer: sheet, clock: clock))
    }
    private var now: Int64 { Int64(clock.now().timeIntervalSince1970) }

    @Test("switching access on asks once, begins with reading and ends by itself")
    func switchingOn() async {
        let (store, access) = await connected()
        #expect(!access.terminalIsOn)
        #expect(await access.setTerminal(true, reason: "why"))
        #expect(await sheet.shown == 1)
        #expect(access.terminalIsOn && !access.scriptingIsOn)
        #expect(ProgramAccess.allCases.filter(access.isPermitted) == [.readHistory])
        #expect(store.settings.security.programAccessUntil == now + 3_600)
        #expect(await access.permit(.changeRules, true, reason: "why"))
        #expect(await sheet.shown == 1, "right after the first confirmation")
        clock.advance(by: 61)
        #expect(await access.permit(.changeSettings, true, reason: "why"))
        #expect(await sheet.shown == 2)
        clock.advance(by: 3_600)
        #expect(!access.terminalIsOn, "the hour is over")
        #expect(access.until == nil)
        #expect(await access.setScripting(true, for: .day, reason: "why"))
        #expect(!access.terminalIsOn, "what ended does not come back with the other switch")
        #expect(ProgramAccess.allCases.filter(access.isPermitted) == [.readHistory])
        #expect(store.settings.security.programAccessUntil == now + 86_400)
    }

    @Test("a confirmation does not outlast its minute while the Mac sleeps")
    func aConfirmationEndsDuringSleep() async {
        let (_, access) = await connected()
        #expect(await access.setTerminal(true, reason: "why"))
        clock.sleepMac(for: 50)
        #expect(await access.permit(.changeRules, true, reason: "why"))
        #expect(await sheet.shown == 1, "the minute is not over")
        clock.sleepMac(for: 20)
        #expect(await access.permit(.changeSettings, true, reason: "why"))
        #expect(await sheet.shown == 2)
    }

    @Test("a refused confirmation changes nothing, and less access needs none")
    func refusedAndNarrowed() async {
        let (store, access) = await connected()
        _ = await access.setTerminal(true, for: .day, reason: "why")
        _ = await access.permit(.changeRules, true, reason: "why")
        await sheet.refuse()
        clock.advance(by: 61)
        let before = store.settings
        #expect(!(await access.permit(.reduceProtection, true, reason: "why")))
        #expect(!(await access.setPeriod(.month, reason: "why")), "a later end")
        #expect(!(await access.setScripting(true, reason: "why")))
        #expect(store.settings == before)
        let shown = await sheet.shown
        #expect(await access.setPeriod(.hour, reason: "why"), "a sooner end")
        #expect(await access.permit(.changeRules, false, reason: "why"))
        #expect(await access.setTerminal(false, reason: "why"))
        #expect(await sheet.shown == shown)
        #expect(store.settings.security == AppSettings.Security(), "switched off, nothing is left for the next time")
    }

    @Test("without the service nothing can be switched on")
    func withoutTheService() async {
        let store = makeStore(clock)
        let access = ProgramAccessModel(settings: store.settingsStore, mirror: store.mirror, authorizer: sheet, clock: clock)
        #expect(!access.isAvailable)
        #expect(!(await access.setTerminal(true, reason: "why")))
        #expect(await sheet.shown == 0)
        #expect(store.settings == AppSettings())
    }

    @Test("letting programs press Allow needs a confirmation, has no end, and no file brings it along")
    func lettingProgramsPressAllow() async {
        let (store, access) = await connected()
        await sheet.refuse()
        #expect(!(await access.setAnswers(true, reason: "why")))
        #expect(!access.answersAreOn)
        await sheet.accept()
        #expect(await access.setAnswers(true, reason: "why"))
        #expect(await sheet.shown == 2)
        #expect(access.answersAreOn && access.until == nil)
        _ = await access.setTerminal(true, reason: "why")
        _ = await access.setTerminal(false, reason: "why")
        #expect(access.answersAreOn, "it is not part of the access that ends")
        let on = store.settings
        #expect(!on.keepingProgramAccess(of: AppSettings()).security.allowProgramAnswers, "a restored backup")
        clock.advance(by: 61)
        let shown = await sheet.shown
        #expect(await access.setAnswers(false, reason: "why"))
        #expect(await sheet.shown == shown, "less needs no confirmation")
    }

    /// An earlier version left only the switch on.
    @Test("a switch without an end counts as off")
    func aSwitchWithoutAnEnd() async {
        let (store, access) = await connected()
        store.settings.security.allowTerminalAccess = true
        #expect(!access.terminalIsOn)
        #expect(!(await access.permit(.changeRules, true, reason: "why")))
        #expect(await access.setTerminal(true, reason: "why"))
        #expect(await sheet.shown == 1)
        #expect(access.terminalIsOn)
    }

    @Test("the record comes from the service")
    func theRecord() async {
        let (_, access) = await connected()
        await access.refreshEntries()
        #expect(access.entries.isEmpty, "a service that does not offer it")
        let entry = ProgramAccessEntry(time: 1_800_000_000, userID: 501, origin: .terminal, operation: .history, outcome: .refused)
        await backend.holdAccessLog([entry])
        await access.refreshEntries()
        #expect(access.entries == [entry])
    }

    /// The local file is the user's, so a program could write it before the service holds settings.
    @Test("a planted local file opens nothing on a new service")
    func aPlantedFileOpensNothing() async throws {
        await backend.setPush(false)
        let store = makeStore(clock)
        store.settings.security.allowTerminalAccess = true
        store.settings.security.allowGUIScripting = true
        store.settings.security.programAccess = ProgramAccess.allCases
        store.settings.security.programAccessUntil = 4_000_000_000
        store.settings.security.allowGlobalRuleEditing = true
        store.settings.general.filterEnabled = false
        store.settings.alert.timeoutSeconds = 55
        await store.attach(backend)
        await clock.waitForSleepers()
        let push = try #require(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        let held = await backend.settingsData
        #expect(try ServiceSettings(json: held) == .ofANewApp)
        #expect(try SettingsEnvelope.decode(held).settings.alert.timeoutSeconds == 55, "the rest is taken")
    }

    @Test("no backup changes the access, agreed to or not")
    func aBackupChangesNoAccess() throws {
        let source = makeStore(clock)
        source.settings.security.allowTerminalAccess = true
        source.settings.security.programAccess = [.changeRules]
        source.settings.security.programAccessUntil = 4_000_000_000
        source.settings.alert.timeoutSeconds = 55
        let target = makeStore(clock)
        try target.repository.importBackup(try source.exportBackup())
        #expect(target.settings.security == AppSettings.Security())
        #expect(target.settings.alert.timeoutSeconds == 55)
        let wizard = BackupController(store: source, vault: DirectoryBackupVault(directory: URL(fileURLWithPath: "/oc-test")), clock: clock)
        let file = try LSBackup.import(wizard.exportBackup(lossless: true).data, options: LSBackupImportOptions(now: clock.now()))
        try target.restoreBackup(file, applyProtectedSettings: true)
        #expect(target.settings.security == AppSettings.Security())
    }

    @Test("permissions a later version adds are left out, and the rest is read")
    func unknownPermissions() throws {
        let json = Data(#"{"allowTerminalAccess":true,"programAccess":["later","changeRules"],"programAccessUntil":1800000000}"#.utf8)
        let security = try JSONDecoder().decode(AppSettings.Security.self, from: json)
        #expect(security.programAccess == [.changeRules])
        #expect(security.programAccessUntil == 1_800_000_000)
    }
}
