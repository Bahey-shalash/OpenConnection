import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing
import SharedTestSupport

/// The backup and restore wizard's model: export, review, authorisation and the restore through the store or the service.
@MainActor struct BackupControllerTests {
    private let scratch = ScratchFolder("backup")
    private func source() throws -> (RuleStore, Rule, Rule) {
        let store = makeStore()
        var a = domainRule(.allow, "example.org", process: "/usr/bin/curl", id: "rule-a")
        a.notes = "kept"
        var b = domainRule(.deny, "ads.example.net", id: "rule-b")
        b.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_900_000_000))
        try store.add(a)
        try store.add(b)
        return (store, a, b)
    }

    @Test("a lossless export restores identical rules and settings")
    func losslessExportRestoresIdenticalRulesAndSettings() async throws {
        let (origin, _, _) = try source()
        origin.settings.alert.timeoutSeconds = 77
        let exporter = BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault())
        let file = try exporter.exportBackup(lossless: true)
        let target = makeStore()
        try target.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = MemoryVault()
        let wizard = BackupController(store: target, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: file.data, name: "mine.lsbackup")
        #expect(wizard.page == .review)
        #expect(wizard.error == nil)
        #expect(wizard.loss.isEmpty, "a lossless export loses nothing on the way back: \(wizard.loss)")
        await wizard.performImport()
        #expect(wizard.page == .finished)
        #expect(wizard.outcome?.success == true)
        #expect(Set(target.rules.map(\.id)) == ["rule-a", "rule-b"])
        #expect(target.rule("rule-a")?.notes == "kept")
        #expect(target.rule("rule-b")?.lifetime?.deadline == Date(timeIntervalSince1970: 1_900_000_000))
        #expect(target.settings.alert.timeoutSeconds == 77)
        #expect(vault.count == 1, "the old configuration was kept first")
        let kept = try LSBackup.import(#require(vault.first), options: LSBackupImportOptions(now: Date()))
        #expect(kept.configuration.policy.rules.map(\.id) == ["old"])
    }

    @Test("a restore that locked editing refuses does not ask for the password first")
    func lockedEditingRefusesBeforeThePassword() async throws {
        let (origin, _, _) = try source()
        let file = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        let target = makeStore()
        target.editingLocked = true
        let auth = CountingAuthorizer(true)
        let wizard = BackupController(store: target, authorizer: auth, vault: MemoryVault())
        wizard.choose(data: file.data, name: "x.lsbackup")
        await wizard.performImport()
        #expect(wizard.error == errorText(StoreError.locked))
        #expect(await auth.reasons.isEmpty)
        #expect(target.rules.isEmpty)
    }

    @Test("a restore can be taken back while its result shows, and nothing is lost either way")
    func restoreCanBeTakenBack() async throws {
        let (origin, _, _) = try source()
        let file = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        let target = makeStore()
        try target.add(domainRule(.allow, "old.example.com", id: "old"))
        target.settings.alert.timeoutSeconds = 33
        let vault = MemoryVault()
        let wizard = BackupController(store: target, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: file.data, name: "x.lsbackup")
        #expect(!wizard.mayGoBack)
        await wizard.performImport()
        #expect(wizard.mayGoBack)
        await wizard.goBackFromRestore()
        #expect(target.rules.map(\.id) == ["old"])
        #expect(target.settings.alert.timeoutSeconds == 33)
        #expect(wizard.wentBack)
        #expect(!wizard.mayGoBack)
        #expect(wizard.outcome?.success == true)
        #expect(vault.count == 2, "what was restored was kept before going back")
        wizard.reset()
        #expect(!wizard.wentBack)
    }

    @Test("a restore under way cannot be left for the step before")
    func noWayBackWhileRestoring() async throws {
        let (origin, _, _) = try source()
        let file = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        let authorizer = BackPressingAuthorizer()
        let wizard = BackupController(store: makeStore(), authorizer: authorizer, vault: MemoryVault())
        await authorizer.press { wizard.back() }
        wizard.choose(data: file.data, name: "x.lsbackup")
        await wizard.performImport()
        #expect(wizard.page == .finished)
        #expect(wizard.outcome?.success == true)
    }

    @Test("a standard export is plain JSON without our extensions")
    func standardExportIsPlainJSONWithoutOurExtensions() throws {
        let (origin, _, _) = try source()
        let plain = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: false)
        let lossless = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        #expect(!String(decoding: plain.data, as: UTF8.self).contains("x-openconnection"))
        #expect(String(decoding: lossless.data, as: UTF8.self).contains("x-openconnection"))
        #expect(LSBackup.sniff(plain.data) == .json)
    }

    @Test("a refused authorisation changes nothing")
    func refusedAuthorizationChangesNothing() async throws {
        let (origin, _, _) = try source()
        let file = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        let target = makeStore()
        try target.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = MemoryVault()
        let auth = CountingAuthorizer(false)
        let wizard = BackupController(store: target, authorizer: auth, vault: vault)
        wizard.choose(data: file.data, name: "x.lsbackup")
        await wizard.performImport()
        #expect(wizard.page == .review)
        #expect(wizard.error != nil)
        #expect(target.rules.map(\.id) == ["old"])
        #expect(vault.count == 0)
        let reasons = await auth.reasons
        #expect(reasons.count == 1, "asked once, right before the import")
    }

    @Test("what a restore would lose is listed before confirming")
    func lossIsListedBeforeConfirming() throws {
        let (origin, _, _) = try source()
        var object = try #require(
            JSONSerialization.jsonObject(
                with: BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: false).data)
                as? [String: Any])
        object["someFutureKey"] = 1
        let wizard = BackupController(store: makeStore(), authorizer: FixedAuthorizer(true), vault: MemoryVault())
        wizard.choose(data: try JSONSerialization.data(withJSONObject: object), name: "future.lsbackup")
        #expect(wizard.page == .review)
        #expect(wizard.loss.contains { $0.kind == .unknownKey })
        wizard.back()
        #expect(wizard.page == .chooseFile)
        #expect(wizard.preview == nil)
    }

    @Test("other formats and garbage are refused with a message")
    func otherFormatsAndGarbageAreRefusedWithAMessage() {
        let wizard = BackupController(store: makeStore(), authorizer: FixedAuthorizer(true), vault: MemoryVault())
        wizard.choose(data: Data("ODREPLOG.0000000 and more".utf8), name: "configuration.xpl")
        #expect(wizard.page == .chooseFile)
        #expect(wizard.error != nil)
        wizard.choose(data: Data("not json".utf8), name: "x.lsbackup")
        #expect(wizard.page == .chooseFile)
        #expect(wizard.error != nil)
    }

    @Test("a restore through the service uses the revision check")
    func restoreThroughTheServiceUsesTheRevisionCheck() async throws {
        let (origin, _, _) = try source()
        let file = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        let vault = MemoryVault()
        let wizard = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: file.data, name: "x.lsbackup")
        // Something else changes the service's rules while the user reads the review page.
        await backend.bump()
        await store.mirror.reloadConfiguration()
        await wizard.performImport()
        #expect(wizard.page == .chooseFile)
        #expect(wizard.error != nil, "the file must be chosen again after the rules changed")
        let rulesAfterRefusal = await backend.configuration.policy.rules.map(\.id)
        #expect(rulesAfterRefusal == ["remote"])
        wizard.choose(data: file.data, name: "x.lsbackup")
        await wizard.performImport()
        #expect(wizard.outcome?.success == true)
        let ids = await backend.configuration.policy.rules.map(\.id)
        #expect(Set(ids) == ["rule-a", "rule-b"])
        let applied = await backend.applied
        #expect(applied.count == 1)
        if case .replaceConfiguration = applied[0].operations.first {} else { Issue.record("expected a replace") }
        #expect(vault.count == 1)
    }

    @Test("a restore the service refuses is reported and keeps a copy")
    func restoreRefusedByTheServiceIsReportedAndKeepsACopy() async throws {
        let (origin, _, _) = try source()
        let file = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        let vault = MemoryVault()
        let wizard = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: file.data, name: "x.lsbackup")
        await backend.bump()  // the service moved on, but this app has not noticed yet
        await wizard.performImport()
        #expect(wizard.outcome?.success == false)
        #expect(vault.count == 1)
        let ids = await backend.configuration.policy.rules.map(\.id)
        #expect(ids == ["remote"], "a conflict leaves the service's rules alone")
    }
}

private final class MemoryVault: BackupVaulting, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [(Data, Data)] = []
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL {
        lock.lock()
        saved.append((lsbackup, appState))
        lock.unlock()
        return URL(fileURLWithPath: "/vault/\(saved.count).lsbackup")
    }
    func copies() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return saved.indices.map { URL(fileURLWithPath: "/vault/\($0 + 1).lsbackup") }
    }
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return saved.count
    }
    var first: Data? {
        lock.lock()
        defer { lock.unlock() }
        return saved.first?.0
    }
}

private actor CountingAuthorizer: AdminAuthorizing {
    let answer: Bool
    private(set) var reasons: [String] = []
    init(_ answer: Bool) { self.answer = answer }
    func authorize(reason: String) async -> Bool {
        reasons.append(reason)
        return answer
    }
}

/// Presses "Back" while the system still asks for the password.
private actor BackPressingAuthorizer: AdminAuthorizing {
    private var back: (@MainActor @Sendable () -> Void)?
    func press(_ back: @escaping @MainActor @Sendable () -> Void) { self.back = back }
    func authorize(reason: String) async -> Bool {
        if let back { await back() }
        return true
    }
}
