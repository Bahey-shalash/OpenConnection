import XCTest
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import OpenConnectionKit

// MARK: lifetimes

@MainActor final class LifetimeMenuTests: XCTestCase {
    func testAlertAndSettingsListsFollowTheVendorOrder() {
        let alert = LifetimeOption.alertOptions
        XCTAssertEqual(alert.first, .forever)
        XCTAssertEqual(alert.last, .once)
        XCTAssertEqual(Array(alert[1...3]), [.untilQuit, .untilLogout, .untilRestart])
        XCTAssertEqual(Array(alert[4...9]), [60, 600, 7200, 86_400, 604_800, 2_592_000].map { .duration($0) })
        XCTAssertEqual(LifetimeOption.settingsOptions, Array(alert.dropLast()), "Settings has no Once")
        XCTAssertEqual(LifetimeOption.alertGroups.map(\.count), [1, 3, 6, 1])
        XCTAssertEqual(LifetimeOption.settingsGroups.count, 3)
    }
    func testTheAlertOffersOnlyOptionsThatHaveAToken() {
        let all = AlertRuleBuilder.lifetimes(for: sampleRequest())
        XCTAssertEqual(all, LifetimeOption.alertOptions)
        let none = AlertRuleBuilder.lifetimes(for: sampleRequest(instance: nil, session: nil, boot: nil))
        XCTAssertEqual(none, LifetimeOption.alertOptions.filter { ![.untilQuit, .untilLogout, .untilRestart].contains($0) })
        XCTAssertEqual(AlertRuleBuilder.lifetimeGroups(for: sampleRequest()).count, 4)
    }
    func testGreyedOptionsGiveAReason() {
        XCTAssertNotNil(AlertRuleBuilder.disabledReason(.forever, for: sampleRequest(), rulesEditable: false, sessionUserID: 501))
        XCTAssertNil(AlertRuleBuilder.disabledReason(.forever, for: sampleRequest(), rulesEditable: true, sessionUserID: 501))
        XCTAssertNil(AlertRuleBuilder.disabledReason(.duration(60), for: sampleRequest(), rulesEditable: false, sessionUserID: 501))
    }
    func testRuleEditorOffersNoUntilLoginForNewRules() {
        XCTAssertEqual(RuleDraft.offeredLifetimeKinds(current: .forever), [.forever, .untilProcessExit, .untilLogout, .untilRestart, .untilDate])
        XCTAssertFalse(RuleDraft.offeredLifetimeKinds(current: .untilDate).contains(.untilLogin))
        XCTAssertTrue(RuleDraft.offeredLifetimeKinds(current: .untilLogin).contains(.untilLogin), "an existing rule still shows its lifetime")
    }
    func testDefaultLifetimeRoundTripsAsTheVendorMenuTag() throws {
        for option in LifetimeOption.settingsOptions {
            var s = AppSettings.Alert()
            s.defaultLifetime = option
            let data = try JSONEncoder().encode(s)
            XCTAssertEqual(try JSONDecoder().decode(AppSettings.Alert.self, from: data).defaultLifetime, option)
        }
        let legacy = try JSONDecoder().decode(AppSettings.Alert.self, from: Data(#"{"defaultLifetime":"tenMinutes"}"#.utf8))
        XCTAssertEqual(legacy.defaultLifetime, .duration(600))
        let unknown = try JSONDecoder().decode(AppSettings.Alert.self, from: Data(#"{"defaultLifetime":"someday"}"#.utf8))
        XCTAssertEqual(unknown.defaultLifetime, AppSettings.Alert().defaultLifetime)
    }
    func testSettingsWithoutUpdateIntervalStillDecode() throws {
        let u = try JSONDecoder().decode(AppSettings.Update.self, from: Data(#"{"automaticChecks":false,"channel":"beta"}"#.utf8))
        XCTAssertFalse(u.automaticChecks)
        XCTAssertEqual(u.channel, .beta)
        XCTAssertEqual(u.interval, 86_400)
    }
}

// MARK: alert to rule

@MainActor final class AlertToRuleTests: XCTestCase {
    func testScopeChoicesSetEndpointPortsAndProtocol() throws {
        let req = sampleRequest()
        func rule(_ scope: AlertScopeKind, _ detail: PortDetail) throws -> Rule {
            var ch = AlertChoice()
            ch.lifetime = .forever
            ch.scope = scope
            ch.portDetail = detail
            return try XCTUnwrap(AlertRuleBuilder.rule(for: req, action: .allow, choice: ch, activeProfileID: nil, now: Date()))
        }
        let host = try rule(.host, .anyPortAndProtocol)
        XCTAssertEqual(host.destination?.value, "files.example.org")
        XCTAssertNil(host.ports)
        XCTAssertNil(host.transport)
        let hostPort = try rule(.host, .specificPortAndProtocol)
        XCTAssertEqual(RuleDraft.formatPorts(hostPort.ports), "443")
        XCTAssertEqual(hostPort.transport, .tcp)
        let portOnly = try rule(.port, .specificPortAndProtocol)
        XCTAssertNil(portOnly.destination)
        XCTAssertEqual(RuleDraft.formatPorts(portOnly.ports), "443")
        let any = try rule(.anyServer, .anyPortAndProtocol)
        XCTAssertNil(any.destination)
        XCTAssertNil(any.ports)
        let domain = try rule(.domain, .anyPortAndProtocol)
        XCTAssertEqual(domain.destination?.kind, .domain)
        XCTAssertEqual(domain.destination?.value, "example.org", "wildcarding chooses the registrable domain")
    }
    func testSubnetWildcardingUsesTheAddressNetwork() {
        XCTAssertEqual(AlertRuleBuilder.subnet(of: "203.0.113.7"), "203.0.113.0/24")
    }
    func testAutomaticConfirmationIsUnapprovedAndShortLived() {
        var ch = AlertChoice()
        ch.lifetime = .forever
        XCTAssertFalse(AlertRuleBuilder.approval(for: ch, automatic: true, markNewRulesUnapproved: false))
        XCTAssertTrue(AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: false))
        XCTAssertFalse(AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: true), "Forever with the switch on stays unapproved")
        ch.lifetime = .duration(600)
        XCTAssertTrue(AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: true))
    }
}

// MARK: updater

private final class FakeUpdater: SoftwareUpdating, @unchecked Sendable {
    private let lock = NSLock()
    var problem: String?
    var outcomes: [Result<UpdateCheckOutcome, Error>] = []
    var installResult: Result<String, Error> = .success("installed")
    private(set) var checks: [Bool] = []
    private(set) var applied: [(UpdateChannel, Bool, TimeInterval)] = []
    private var skipped: [String] = []
    var configurationProblem: String? { problem }
    func apply(channel: UpdateChannel, automatic: Bool, interval: TimeInterval) {
        lock.lock()
        applied.append((channel, automatic, interval))
        lock.unlock()
    }
    func check(force: Bool) async throws -> UpdateCheckOutcome {
        let next: Result<UpdateCheckOutcome, Error> = lock.withLock {
            checks.append(force)
            return outcomes.isEmpty ? .success(.upToDate) : outcomes.removeFirst()
        }
        return try next.get()
    }
    func skip(version: String) {
        lock.lock()
        skipped.append(version)
        lock.unlock()
    }
    func skippedVersions() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return skipped
    }
    func clearSkipped() {
        lock.lock()
        skipped = []
        lock.unlock()
    }
    func install(_ offer: UpdateOffer) async throws -> String { try installResult.get() }
    func rollback() throws -> String { "rolled back" }
}

@MainActor final class UpdaterTests: XCTestCase {
    private let offer = UpdateOffer(version: "2.0", build: 20, channel: "beta", releaseNotesURL: URL(string: "https://example.org/notes"), sizeBytes: 1_000_000)
    func testBuiltInEndpointIsEmptyAndReportsNoFeed() {
        XCTAssertEqual(UpdateEndpoint.builtIn, UpdateEndpoint(feedURL: "", publicKeyBase64: "", allowedHosts: []))
        XCTAssertFalse(UpdateEndpoint.builtIn.isConfigured)
        XCTAssertTrue(UpdateEndpoint.builtIn.problem?.contains("No update feed is configured") == true)
        XCTAssertNotNil(PackageUpdater.make(endpoint: .builtIn).configurationProblem)
    }
    func testEndpointValidation() {
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertNotNil(UpdateEndpoint(feedURL: "http://example.org/a.json", publicKeyBase64: key).problem, "HTTP is refused")
        XCTAssertNotNil(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: "").problem, "a feed without a pinned key is not trusted")
        XCTAssertNotNil(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: "bm90IGEga2V5").problem)
        XCTAssertNil(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: key).problem)
    }
    func testUnconfiguredCheckSaysSoAndNeverCallsTheUpdater() async {
        let model = AppModel()
        await model.checkForUpdates()
        XCTAssertEqual(model.updateStatus, model.updates.configurationProblem)
        XCTAssertNotNil(model.store.settings.update.lastChecked)
        let direct = AppModel(updater: FakeUpdater())
        XCTAssertTrue(direct.updates.isConfigured)
    }
    func testCheckPushesTheUsersChoicesAndShowsTheOffer() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(offer))]
        let model = AppModel(updater: fake)
        model.store.settings.update.channel = .beta
        model.store.settings.update.interval = UpdateInterval.weekly.rawValue
        model.store.settings.update.automaticChecks = false
        await model.checkForUpdates()
        XCTAssertEqual(fake.checks, [true], "Check Now forces the check")
        XCTAssertEqual(fake.applied.last?.0, .beta)
        XCTAssertEqual(fake.applied.last?.1, false)
        XCTAssertEqual(fake.applied.last?.2, 604_800)
        XCTAssertEqual(model.updates.offer, offer)
        XCTAssertEqual(model.updateStatus, "Version 2.0 is available (beta).")
        XCTAssertEqual(model.store.settings.update.lastResult, model.updateStatus)
    }
    func testAutomaticCheckObeysTheSwitchAndIsNotForced() async {
        let fake = FakeUpdater()
        let model = AppModel(updater: fake)
        model.store.settings.update.automaticChecks = false
        await model.updates.checkIfDue()
        XCTAssertTrue(fake.checks.isEmpty)
        model.store.settings.update.automaticChecks = true
        await model.updates.checkIfDue()
        XCTAssertEqual(fake.checks, [false])
    }
    func testSkipInstallAndFailure() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(offer)), .failure(UpdateModelTestError.network)]
        let model = AppModel(updater: fake)
        await model.checkForUpdates()
        model.updates.skipOffered()
        XCTAssertEqual(model.updates.skipped, ["2.0"])
        XCTAssertNil(model.updates.offer)
        model.updates.clearSkipped()
        XCTAssertTrue(model.updates.skipped.isEmpty)
        await model.checkForUpdates()
        XCTAssertTrue(model.updateStatus?.contains("The update failed") == true)
        fake.outcomes = [.success(.available(offer))]
        await model.checkForUpdates()
        await model.updates.installOffered()
        XCTAssertEqual(model.updates.state, .installed("installed"))
        fake.outcomes = [.success(.available(offer))]
        fake.installResult = .failure(UpdateModelTestError.network)
        await model.checkForUpdates()
        await model.updates.installOffered()
        if case .failed = model.updates.state {} else { XCTFail("expected a failure") }
        model.updates.rollback()
        XCTAssertEqual(model.updates.state, .installed("rolled back"))
    }
}
private enum UpdateModelTestError: Error { case network }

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
        await store.reloadConfiguration()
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

// MARK: change protection

@MainActor final class ChangeProtectionTests: XCTestCase {
    private func record(_ key: String) throws -> CodeRequirementRecord {
        try FakeBackend.decode([
            "key": key, "path": "/Applications/\(key).app", "requirement": "identifier \"\(key)\"", "identifier": key, "teamIdentifier": "ABCDE12345",
            "signatureKind": "developer", "createdAt": "2026-10-01T00:00:00Z", "updatedAt": "2026-10-01T00:00:00Z", "acceptedModifications": 0
        ])
    }
    func testCodeRequirementsListAndRemoval() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        await backend.setRequirements([try record("a"), try record("b")])
        let store = makeStore()
        await store.attach(backend)
        XCTAssertEqual(store.codeRequirements.map(\.key), ["a", "b"])
        await store.removeCodeRequirement(key: "a")
        XCTAssertEqual(store.codeRequirements.map(\.key), ["b"])
        await store.removeCodeRequirement(key: "missing")
        XCTAssertNotNil(store.syncMessage)
    }
    func testRecryptUsesTheKnownRevisionAndRemembersTheResult() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        let result = await store.recryptConfiguration(newKeyIdentifier: "key-2")
        XCTAssertEqual(result?.keyIdentifier, "key-2")
        XCTAssertEqual(store.lastRecrypt?.rewritten, ["configuration", "settings"])
        let calls = await backend.recrypts
        XCTAssertEqual(calls.map(\.1), ["key-2"])
        await backend.bump()  // a stale revision is refused and the store re-reads
        let stale = await store.recryptConfiguration(newKeyIdentifier: "key-3")
        _ = stale
        let local = makeStore()
        let none = await local.recryptConfiguration(newKeyIdentifier: "x")
        XCTAssertNil(none)
    }
    func testLogCategoriesCanBeSetOneByOneOrAllAtOnce() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        await backend.setLogs(try ["policy", "xpc"].map { try FakeBackend.decode(["name": $0, "level": "notice", "subsystem": "org.example"]) })
        let store = makeStore()
        await store.attach(backend)
        await store.refreshLogCategories()
        XCTAssertEqual(store.logCategories.map(\.name), ["policy", "xpc"])
        await store.setLogCategory("xpc", level: .debug)
        XCTAssertEqual(store.logCategories.map(\.level), [.notice, .debug])
        await store.setLogCategory("*", level: .off)
        XCTAssertEqual(store.logCategories.map(\.level), [.off, .off])
    }

    // identity change panel
    private func change() throws -> IdentityChange {
        let stored: [String: Any] = [
            "identifier": "com.example.tool", "teamIdentifier": "ABCDE12345", "cdHash": Data([1, 2, 3]).base64EncodedString(), "signatureKind": "developer",
            "requirement": "identifier \"com.example.tool\"", "storedAt": "2026-10-01T00:00:00Z"
        ]
        let current: [String: Any] = [
            "identifier": "com.example.tool", "teamIdentifier": "ZZZZZ99999", "cdHash": Data([9, 9]).base64EncodedString(), "signatureKind": "developer",
            "designatedRequirement": "identifier \"com.example.tool\"", "validity": "valid"
        ]
        return try FakeBackend.decode([
            "severity": "modified",
            "subjects": [
                [
                    "role": "process", "path": "/usr/local/bin/tool", "stored": stored, "current": current, "issues": ["teamChanged", "codeHashChanged"],
                    "acceptable": true
                ]
            ]
        ])
    }
    final class IdentitySource: PromptSource, @unchecked Sendable {
        var requests: [AlertRequest]
        private(set) var actions: [IdentityChangeAction] = []
        var next: AlertRequest?
        init(_ r: [AlertRequest]) { requests = r }
        func fetchRequests() async throws -> [AlertRequest] { requests }
        func respond(to request: AlertRequest, action: Action) async throws { requests.removeAll { $0.id == request.id } }
        func resolvesIdentityChange(_ request: AlertRequest) async -> Bool { request.identityChange != nil }
        func resolveIdentityChange(_ request: AlertRequest, action: IdentityChangeAction) async throws -> IdentityResolution {
            actions.append(action)
            if action == .denyAnyConnection {
                requests.removeAll { $0.id == request.id }
                return IdentityResolution(
                    action: action, answered: true, answeredAs: .deny, next: nil, updatedKeys: [], removedKeys: [], ruleID: "deny-1", ruleError: nil)
            }
            return IdentityResolution(
                action: action, answered: false, answeredAs: nil, next: next, updatedKeys: ["k"], removedKeys: [], ruleID: nil, ruleError: nil)
        }
    }
    func testServiceIdentityPanelDenyAnswersTheFlowAndLeavesTheQueue() async throws {
        let req = AlertRequest(
            flowID: UUID().uuidString, processPath: "/usr/local/bin/tool", processCodeID: "com.example.tool", processTeam: "ZZZZZ99999",
            remoteAddress: "203.0.113.7", remotePort: 443, identityChange: try change())
        let source = IdentitySource([req])
        let store = makeStore()
        let c = AlertCoordinator()
        c.source = source
        c.authoring = store
        c.settings = { store.settings.alert }
        await c.refresh()
        XCTAssertTrue(c.identityViaService(req))
        await c.resolveIdentity(.denyAnyConnection)
        XCTAssertEqual(source.actions, [.denyAnyConnection])
        XCTAssertTrue(c.pending.isEmpty)
        XCTAssertTrue(c.status.contains("A deny rule for every connection"))
    }
    func testAcceptingTheModificationKeepsAskingWhenPolicyStillAsks() async throws {
        var req = AlertRequest(
            flowID: UUID().uuidString, processPath: "/usr/local/bin/tool", processCodeID: "com.example.tool", processTeam: "ZZZZZ99999",
            remoteAddress: "203.0.113.7", remotePort: 443, identityChange: try change())
        let source = IdentitySource([req])
        var follow = req
        follow = AlertRequest(
            id: req.id, flowID: req.flowID, processPath: req.processPath, processCodeID: req.processCodeID, processTeam: req.processTeam,
            remoteAddress: req.remoteAddress, remotePort: 443)
        source.next = follow
        req = follow
        let store = makeStore()
        let c = AlertCoordinator()
        c.source = source
        c.authoring = store
        c.settings = { store.settings.alert }
        await c.refresh()
        await c.resolveIdentity(.acceptModification)
        XCTAssertEqual(c.pending.count, 1)
        XCTAssertNil(c.current?.identityChange, "the same prompt returns with its usual buttons")
        XCTAssertTrue(c.status.contains("still needs your answer"))
    }
}
