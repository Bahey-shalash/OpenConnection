import XCTest
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import OpenConnectionKit
import PolicyWire

// MARK: backup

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

@MainActor final class BackupWizardTests: XCTestCase {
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
    func testLosslessExportRestoresIdenticalRulesAndSettings() async throws {
        let (origin, _, _) = try source()
        origin.settings.alert.timeoutSeconds = 77
        let exporter = BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault())
        let file = try exporter.exportBackup(lossless: true)
        let target = makeStore()
        try target.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = MemoryVault()
        let wizard = BackupController(store: target, authorizer: FixedAuthorizer(true), vault: vault)
        wizard.choose(data: file.data, name: "mine.lsbackup")
        XCTAssertEqual(wizard.page, .review)
        XCTAssertNil(wizard.error)
        XCTAssertTrue(wizard.loss.isEmpty, "a lossless export loses nothing on the way back: \(wizard.loss)")
        await wizard.performImport()
        XCTAssertEqual(wizard.page, .finished)
        XCTAssertEqual(wizard.outcome?.success, true)
        XCTAssertEqual(Set(target.rules.map(\.id)), ["rule-a", "rule-b"])
        XCTAssertEqual(target.rule("rule-a")?.notes, "kept")
        XCTAssertEqual(target.rule("rule-b")?.lifetime?.deadline, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(target.settings.alert.timeoutSeconds, 77)
        XCTAssertEqual(vault.count, 1, "the old configuration was kept first")
        let kept = try LSBackup.import(XCTUnwrap(vault.first), options: LSBackupImportOptions(now: Date()))
        XCTAssertEqual(kept.configuration.policy.rules.map(\.id), ["old"])
    }
    func testStandardExportIsPlainJSONWithoutOurExtensions() throws {
        let (origin, _, _) = try source()
        let plain = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: false)
        let lossless = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        XCTAssertFalse(String(decoding: plain.data, as: UTF8.self).contains("x-openconnection"))
        XCTAssertTrue(String(decoding: lossless.data, as: UTF8.self).contains("x-openconnection"))
        XCTAssertEqual(LSBackup.sniff(plain.data), .json)
    }
    func testRefusedAuthorizationChangesNothing() async throws {
        let (origin, _, _) = try source()
        let file = try BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: true)
        let target = makeStore()
        try target.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = MemoryVault()
        let auth = CountingAuthorizer(false)
        let wizard = BackupController(store: target, authorizer: auth, vault: vault)
        wizard.choose(data: file.data, name: "x.lsbackup")
        await wizard.performImport()
        XCTAssertEqual(wizard.page, .review)
        XCTAssertNotNil(wizard.error)
        XCTAssertEqual(target.rules.map(\.id), ["old"])
        XCTAssertEqual(vault.count, 0)
        let reasons = await auth.reasons
        XCTAssertEqual(reasons.count, 1, "asked once, right before the import")
    }
    func testLossIsListedBeforeConfirming() throws {
        let (origin, _, _) = try source()
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: BackupController(store: origin, authorizer: FixedAuthorizer(true), vault: MemoryVault()).exportBackup(lossless: false).data)
                as? [String: Any])
        object["someFutureKey"] = 1
        let wizard = BackupController(store: makeStore(), authorizer: FixedAuthorizer(true), vault: MemoryVault())
        wizard.choose(data: try JSONSerialization.data(withJSONObject: object), name: "future.lsbackup")
        XCTAssertEqual(wizard.page, .review)
        XCTAssertTrue(wizard.loss.contains { $0.kind == .unknownKey })
        wizard.back()
        XCTAssertEqual(wizard.page, .chooseFile)
        XCTAssertNil(wizard.preview)
    }
    func testOtherFormatsAndGarbageAreRefusedWithAMessage() {
        let wizard = BackupController(store: makeStore(), authorizer: FixedAuthorizer(true), vault: MemoryVault())
        wizard.choose(data: Data("ODREPLOG.0000000 and more".utf8), name: "configuration.xpl")
        XCTAssertEqual(wizard.page, .chooseFile)
        XCTAssertNotNil(wizard.error)
        wizard.choose(data: Data("not json".utf8), name: "x.lsbackup")
        XCTAssertEqual(wizard.page, .chooseFile)
        XCTAssertNotNil(wizard.error)
    }
    func testRestoreThroughTheServiceUsesTheRevisionCheck() async throws {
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
        XCTAssertEqual(wizard.page, .chooseFile)
        XCTAssertNotNil(wizard.error, "the file must be chosen again after the rules changed")
        let rulesAfterRefusal = await backend.configuration.policy.rules.map(\.id)
        XCTAssertEqual(rulesAfterRefusal, ["remote"])
        wizard.choose(data: file.data, name: "x.lsbackup")
        await wizard.performImport()
        XCTAssertEqual(wizard.outcome?.success, true)
        let ids = await backend.configuration.policy.rules.map(\.id)
        XCTAssertEqual(Set(ids), ["rule-a", "rule-b"])
        let applied = await backend.applied
        XCTAssertEqual(applied.count, 1)
        if case .replaceConfiguration = applied[0].operations.first {} else { XCTFail("expected a replace") }
        XCTAssertEqual(vault.count, 1)
    }
    func testRestoreRefusedByTheServiceIsReportedAndKeepsACopy() async throws {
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
        XCTAssertEqual(wizard.outcome?.success, false)
        XCTAssertEqual(vault.count, 1)
        let ids = await backend.configuration.policy.rules.map(\.id)
        XCTAssertEqual(ids, ["remote"], "a conflict leaves the service's rules alone")
    }
    func testVaultKeepsTheNewestEight() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = DirectoryBackupVault(directory: dir)
        for i in 0..<11 {
            _ = try vault.saveCopy(
                lsbackup: Data("{\"n\":\(i)}".utf8), appState: Data("{}".utf8), now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 10))
        }
        let kept = vault.copies()
        XCTAssertEqual(kept.count, 8)
        XCTAssertEqual(try String(contentsOf: kept[0], encoding: .utf8), "{\"n\":10}", "newest first")
        let attrs = try FileManager.default.attributesOfItem(atPath: kept[0].path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
}
