import XCTest
import PolicyCore
import PolicyService
import ConnectionHistory
import AgentClient
@testable import OpenConnectionCLI
import PolicyWire

final class SeenOptions: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [ConnectionOptions] = []
    func add(_ o: ConnectionOptions) { lock.withLock { list.append(o) } }
    var items: [ConnectionOptions] { lock.withLock { list } }
}

final class CommandTests: XCTestCase {
    func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    // MARK: global behaviour
    func testVersionAndOverviewHelp() async {
        let s = service()
        let v1 = await invoke(["--version"], service: s)
        let v = v1
        XCTAssertEqual(v.status, 0)
        XCTAssertTrue(v.out.hasPrefix("openconnection"))
        let v2 = await invoke(["--help"], service: s)
        let h = v2
        XCTAssertEqual(h.status, 0)
        for name in ["export-model", "restore-model", "update-rule-groups", "capture-traffic"] { XCTAssertTrue(h.out.contains(name)) }
        let v3 = await invoke([], service: s)
        let none = v3
        XCTAssertEqual(none.status, 2)
        XCTAssertTrue(none.err.contains("usage:"))
        let v4 = await invoke(["frobnicate"], service: s)
        let unknown = v4
        XCTAssertEqual(unknown.status, 2)
        XCTAssertTrue(unknown.err.contains("unknown command"))
        let v5 = await invoke(["log", "--nope"], service: s)
        let bad = v5
        XCTAssertEqual(bad.status, 2)
        let v6 = await invoke(["profile", "--help"], service: s)
        let sub = v6
        XCTAssertEqual(sub.status, 0)
        XCTAssertTrue(sub.out.contains("--activate"))
        XCTAssertTrue(s.calls.isEmpty, "help and usage errors never touch the service")
    }
    func testUserOptionOnlyAcceptsTheCallersUser() async {
        let s = service()
        let v7 = await invoke(["-u", "alice", "restrictions"], service: s)
        let ok = v7
        XCTAssertEqual(ok.status, 0, ok.err)
        let v8 = await invoke(["--user", "501", "restrictions"], service: s)
        let numeric = v8
        XCTAssertEqual(numeric.status, 0)
        let v9 = await invoke(["-u", "bob", "restrictions"], service: s)
        let other = v9
        XCTAssertEqual(other.status, 1)
        XCTAssertTrue(other.err.contains("cannot act for user 502"))
        let v10 = await invoke(["-u", "nobody", "restrictions"], service: s)
        let ghost = v10
        XCTAssertEqual(ghost.status, 2)
    }
    func testConnectionOptionsComeFromFlagsThenEnvironment() async throws {
        let seenBox = SeenOptions()
        var env = makeEnvironment(service())
        env.connect = { o in
            seenBox.add(o)
            return FakeService()
        }
        env.environment = ["OPENCONNECTION_SERVICE": "env.service", "OPENCONNECTION_TEAM": "ABCDE12345"]
        _ = await CLI.run(["--bundle-id", "com.example.svc", "--timeout", "3", "--user-service", "restrictions"], env: env)
        let o = try XCTUnwrap(seenBox.items.first)
        XCTAssertEqual(o.serviceName, "env.service")
        XCTAssertEqual(o.team, "ABCDE12345")
        XCTAssertEqual(o.bundleIdentifier, "com.example.svc")
        XCTAssertEqual(o.timeoutSeconds, 3)
        XCTAssertFalse(o.privileged)
        _ = await CLI.run(["--timeout", "99", "restrictions"], env: env)
    }
    /// Pins invariants.md X46: a flag beats its OPENCONNECTION_* variable, the code-hash variable is read, and the installed default is
    /// not added beside a pin the user named.
    func testFlagsBeatTheEnvironmentAndAnyPinStopsTheInstalledDefault() async throws {
        let seenBox = SeenOptions()
        var env = makeEnvironment(service())
        env.connect = { o in
            seenBox.add(o)
            return FakeService()
        }
        env.installedService = .installed(team: "ABCDE12345")
        env.environment = ["OPENCONNECTION_SERVICE": "env.service", "OPENCONNECTION_TEAM": "ENVTEAM123", "OPENCONNECTION_BUNDLE_ID": "com.example.env"]
        _ = await CLI.run(["--service", "flag.service", "--team", "FLAGTEAM12", "restrictions"], env: env)
        let flagged = try XCTUnwrap(seenBox.items.last)
        XCTAssertEqual(flagged.serviceName, "flag.service")
        XCTAssertEqual(flagged.team, "FLAGTEAM12")
        XCTAssertEqual(flagged.bundleIdentifier, "com.example.env")
        env.environment = ["OPENCONNECTION_CODE_HASH": String(repeating: "ab", count: 20), "OPENCONNECTION_SERVICE": "hash.service"]
        _ = await CLI.run(["restrictions"], env: env)
        let hashed = try XCTUnwrap(seenBox.items.last)
        XCTAssertEqual(hashed.codeHash, String(repeating: "ab", count: 20))
        XCTAssertEqual(hashed.serviceName, "hash.service")
        XCTAssertNil(hashed.team, "the installed default is not added beside a named pin")
        XCTAssertNil(hashed.bundleIdentifier)
    }
    func testBundledCopyUsesTheInstalledServiceOnlyWhenNothingIsNamed() async throws {
        let seenBox = SeenOptions()
        var env = makeEnvironment(service())
        env.connect = { o in
            seenBox.add(o)
            return FakeService()
        }
        env.installedService = .installed(team: "ABCDE12345")
        _ = await CLI.run(["restrictions"], env: env)
        let installed = try XCTUnwrap(seenBox.items.first)
        XCTAssertEqual(installed.serviceName, "local.openconnection.policy.agent")
        XCTAssertEqual(installed.team, "ABCDE12345")
        XCTAssertEqual(installed.bundleIdentifier, "local.openconnection.daemon")
        XCTAssertNoThrow(try ServiceConnector.makeConfiguration(installed))
        _ = await CLI.run(["--service", "other.service", "restrictions"], env: env)
        let named = try XCTUnwrap(seenBox.items.last)
        XCTAssertEqual(named.serviceName, "other.service")
        XCTAssertNil(named.team, "a named service is never pinned to the installed one's identity")
    }
    func testMissingPinIsRefusedBeforeConnecting() {
        var o = ConnectionOptions()
        XCTAssertThrowsError(try ServiceConnector.makeConfiguration(o)) { XCTAssertTrue(($0 as? CLIError)?.message.contains("--service") == true) }
        o.serviceName = "svc"
        XCTAssertThrowsError(try ServiceConnector.makeConfiguration(o)) { XCTAssertTrue(($0 as? CLIError)?.message.contains("pinned") == true) }
        o.codeHash = "abc"
        XCTAssertThrowsError(try ServiceConnector.makeConfiguration(o))
        o.codeHash = String(repeating: "ab", count: 20)
        XCTAssertNoThrow(try ServiceConnector.makeConfiguration(o))
        o.codeHash = nil
        o.team = "ABCDE12345"
        o.bundleIdentifier = "com.example.svc"
        XCTAssertNoThrow(try ServiceConnector.makeConfiguration(o))
        o.team = "short"
        XCTAssertThrowsError(try ServiceConnector.makeConfiguration(o))
    }

    // MARK: export / restore
    func testExportToStdoutAndFile() async throws {
        let s = service()
        s.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":true}}}"#.utf8)
        s.settingsRevision = 3
        let files = MemoryFiles()
        let v11 = await invoke(["export-model"], service: s, files: files)
        let r = v11
        XCTAssertEqual(r.status, 0, r.err)
        let model = try WireCoding.decoder.decode(ModelFile.self, from: Data(r.out.utf8))
        XCTAssertEqual(model.format, "OpenConnection.Model")
        XCTAssertEqual(model.revision, 7)
        XCTAssertEqual(model.settingsRevision, 3)
        XCTAssertEqual(model.configuration.policy.rules.count, 3)
        XCTAssertEqual(model.configuration.profiles.count, 2)
        XCTAssertEqual(model.settings?.lookup("settings.security.allowTerminalAccess"), .bool(true))
        let v12 = await invoke(["export-model", "/tmp/m.json"], service: s, files: files)
        let f = v12
        XCTAssertEqual(f.status, 0)
        XCTAssertTrue(f.err.contains("Exported revision 7"))
        XCTAssertNotNil(files["/tmp/m.json"])
        let v13 = await invoke(["export-model", "/tmp/m.json"], service: s, files: files)
        let again = v13
        XCTAssertEqual(again.status, 1)
        XCTAssertTrue(again.err.contains("--force"))
        let v14 = await invoke(["export-model", "--force", "/tmp/m.json"], service: s, files: files)
        let forced = v14
        XCTAssertEqual(forced.status, 0)
    }
    func testRestoreRoundTripWithRevisionCheck() async throws {
        let source = service()
        source.settingsData = Data(#"{"a":1}"#.utf8)
        source.settingsRevision = 1
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        target.revision = 20
        target.settingsRevision = 5
        let v15 = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        let r = v15
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertTrue(r.out.contains("Restored 3 rules, 2 groups, 2 profiles, settings"), r.out)
        XCTAssertEqual(target.configuration.policy.rules.map(\.id), ["r1", "r2", "r3"])
        XCTAssertEqual(target.revision, 21)
        XCTAssertEqual(try JSONValue.parse(target.settingsData).lookup("a"), .number(1))
        XCTAssertEqual(target.settingsRevision, 6)
        XCTAssertEqual(target.calls, ["updateConfiguration(20)", "updateSettings(5)"], "each write names the revision read just before")
    }
    func testRestoreRefusesWhenSomeoneElseWritesInBetween() async {
        let source = service()
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        target.raceBeforeNextWrite = true
        let r = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.err.contains("changed meanwhile"), r.err)
        XCTAssertTrue(target.configuration.policy.rules.isEmpty, "nothing was applied")
    }
    func testRestoreExpectRevisionAndDryRun() async {
        let source = service()
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        target.revision = 4
        let wrong = await invoke(["restore-model", "--expect-revision", "9", "/tmp/m.json"], service: target, files: files)
        XCTAssertEqual(wrong.status, 1)
        XCTAssertTrue(wrong.err.contains("revision 4, not 9"))
        let dry = await invoke(["restore-model", "-n", "--expect-revision", "4", "/tmp/m.json"], service: target, files: files)
        XCTAssertEqual(dry.status, 0)
        XCTAssertTrue(dry.out.hasPrefix("Dry run"))
        XCTAssertEqual(target.revision, 4)
        XCTAssertTrue(target.calls.isEmpty)
        let v16 = await invoke(["restore-model", "--expect-revision", "x", "/tmp/m.json"], service: target, files: files)
        let nan = v16
        XCTAssertEqual(nan.status, 2)
    }
    func testRestoreUserListingAndMapping() async throws {
        let source = service()
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        let list = await invoke(["restore-model", "-l", "/tmp/m.json"], service: target, files: files)
        XCTAssertTrue(list.out.contains("user 501: 1 rules") && list.out.contains("user 502: 1 rules") && list.out.contains("global rules): 1 rules"), list.out)
        XCTAssertTrue(target.calls.isEmpty)
        let mapped = await invoke(["restore-model", "-m", "501 > 600", "/tmp/m.json"], service: target, files: files)
        XCTAssertEqual(mapped.status, 0, mapped.err)
        XCTAssertTrue(mapped.out.contains("1 rules of unmapped users dropped"))
        let rules = Dictionary(uniqueKeysWithValues: target.configuration.policy.rules.map { ($0.id, $0.userID) })
        XCTAssertEqual(rules["r1"] ?? 0, 600)
        XCTAssertNil(target.configuration.policy.rules.first { $0.id == "r2" })
        XCTAssertEqual(target.configuration.policy.rules.count, 2)
        let v17 = await invoke(["restore-model", "-m", "nonsense", "/tmp/m.json"], service: target, files: files)
        let bad = v17
        XCTAssertEqual(bad.status, 2)
    }
    func testRestoreFromStdinPreserveTerminalAccessAndNoSettings() async throws {
        let source = service()
        source.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false}}}"#.utf8)
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        files.stdin = files["/tmp/m.json"]!
        let target = FakeService()
        target.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":true}}}"#.utf8)
        let v18 = await invoke(["restore-model", "-t"], service: target, files: files)
        let r = v18
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertEqual(
            try JSONValue.parse(target.settingsData).lookup("settings.security.allowTerminalAccess"), .bool(true), "kept on although the file says off")
        let without = FakeService()
        without.settingsData = Data(#"{"keep":1}"#.utf8)
        let v19 = await invoke(["restore-model", "--no-settings"], service: without, files: files)
        let n = v19
        XCTAssertEqual(n.status, 0)
        XCTAssertEqual(try JSONValue.parse(without.settingsData).lookup("keep"), .number(1))
        XCTAssertEqual(without.calls, ["updateConfiguration(7)"])
        let v20 = await invoke(["restore-model", "-p", "secret"], service: target, files: files)
        let pw = v20
        XCTAssertEqual(pw.status, 3)
    }
    func testRestoreRejectsGarbageAndInvalidModels() async throws {
        let files = MemoryFiles()
        let target = FakeService()
        files["/tmp/bad"] = Data("not json".utf8)
        let v21 = await invoke(["restore-model", "/tmp/bad"], service: target, files: files).status
        XCTAssertEqual(v21, 1)
        files["/tmp/wrong"] = Data(#"{"format":"Other","schema":1}"#.utf8)
        let v22 = await invoke(["restore-model", "/tmp/wrong"], service: target, files: files).status
        XCTAssertEqual(v22, 1)
        let v23 = await invoke(["restore-model", "/tmp/missing"], service: target, files: files).status
        XCTAssertEqual(v23, 1)
        // A model with a rule that refers to an unknown profile fails local validation and is never sent.
        let source = service()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        var text = String(decoding: files["/tmp/m.json"]!, as: UTF8.self)
        text = text.replacingOccurrences(of: #""id" : "r1""#, with: #""id" : "r1", "profileID" : "ghost""#)
        files["/tmp/invalid"] = Data(text.utf8)
        let r = await invoke(["restore-model", "/tmp/invalid"], service: target, files: files)
        XCTAssertEqual(r.status, 1, r.err + r.out)
        XCTAssertTrue(target.calls.isEmpty)
    }
    func testRestoreReportsServiceRefusal() async {
        let source = service()
        let files = MemoryFiles()
        _ = await invoke(["export-model", "/tmp/m.json"], service: source, files: files)
        let target = FakeService()
        target.failNextUpdateWith = .unauthorized
        let r = await invoke(["restore-model", "/tmp/m.json"], service: target, files: files)
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.err.contains("not authorised"))
    }

    // MARK: preferences
    func testPreferencesListReadWriteRemove() async throws {
        let s = service()
        s.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false},"alert":{"timeoutSeconds":30}},"name":"x"}"#.utf8)
        let list = await invoke(["list-preferences"], service: s)
        XCTAssertEqual(list.out, "name = x\nsettings.alert.timeoutSeconds = 30\nsettings.security.allowTerminalAccess = false\n")
        let v24 = await invoke(["list-preferences", "-u"], service: s)
        let user = v24
        XCTAssertEqual(user.out, "")
        XCTAssertTrue(user.err.contains("machine-wide"))
        let v25 = await invoke(["list-preferences", "-g", "-u"], service: s)
        let both = v25
        XCTAssertEqual(both.status, 2)
        let v26 = await invoke(["read-preference", "settings.alert.timeoutSeconds"], service: s)
        let one = v26
        XCTAssertEqual(one.out, "30\n")
        let v27 = await invoke(["read-preference", "name", "settings.security.allowTerminalAccess"], service: s)
        let many = v27
        XCTAssertEqual(many.out, "name = x\nsettings.security.allowTerminalAccess = false\n")
        let v28 = await invoke(["read-preference", "-j", "name"], service: s)
        let json = v28
        XCTAssertEqual(json.out, "\"x\"\n")
        let v29 = await invoke(["read-preference", "nope"], service: s)
        let missing = v29
        XCTAssertEqual(missing.status, 1)
        XCTAssertTrue(missing.err.contains("nope"))
        let v30 = await invoke(["read-preference"], service: s)
        let noKey = v30
        XCTAssertEqual(noKey.status, 2)

        let w = await invoke(["write-preference", "settings.alert.timeoutSeconds", "45"], service: s)
        XCTAssertEqual(w.status, 0, w.err)
        XCTAssertEqual(try JSONValue.parse(s.settingsData).lookup("settings.alert.timeoutSeconds"), .number(45))
        XCTAssertEqual(s.settingsRevision, 1)
        _ = await invoke(["write-preference", "-s", "label", "123"], service: s)
        XCTAssertEqual(try JSONValue.parse(s.settingsData).lookup("label"), .string("123"))
        _ = await invoke(["write-preference", "newflag", "true"], service: s)
        XCTAssertEqual(try JSONValue.parse(s.settingsData).lookup("newflag"), .bool(true))
        let v31 = await invoke(["write-preference", "-r", "name"], service: s)
        let rm = v31
        XCTAssertEqual(rm.status, 0)
        XCTAssertNil(try JSONValue.parse(s.settingsData).lookup("name"))
        let v32 = await invoke(["write-preference", "-r", "name"], service: s)
        let rmMissing = v32
        XCTAssertEqual(rmMissing.status, 1)
        let v33 = await invoke(["write-preference", "k"], service: s)
        let noValue = v33
        XCTAssertEqual(noValue.status, 2)
        let v34 = await invoke(["write-preference", "-r", "k", "v"], service: s)
        let both2 = v34
        XCTAssertEqual(both2.status, 2)
    }
    /// The fail mode (owner decision 1) is a preference like any other: `settings.general.filterFailMode`, read by the service.
    func testTheFailModeIsWrittenAndReadAsAPreference() async throws {
        let s = service()
        s.settingsData = Data(#"{"schema":1,"settings":{"general":{"filterEnabled":true}}}"#.utf8)
        let written = await invoke(["write-preference", "settings.general.filterFailMode", "denyOnOverload"], service: s)
        XCTAssertEqual(written.status, 0, written.err)
        XCTAssertEqual(ServiceSettings(json: s.settingsData).filterFailMode, .denyOnOverload)
        let read = await invoke(["read-preference", "settings.general.filterFailMode"], service: s)
        XCTAssertEqual(read.out, "denyOnOverload\n")
        let removed = await invoke(["write-preference", "-r", "settings.general.filterFailMode"], service: s)
        XCTAssertEqual(removed.status, 0, removed.err)
        XCTAssertEqual(ServiceSettings(json: s.settingsData).filterFailMode, .allow, "without the key the mode is allow")
    }
    func testWritePreferenceSurfacesRevisionConflict() async {
        let s = service()
        s.settingsRevision = 0
        let v35 = await invoke(["write-preference", "a", "1"], service: s)
        let task = v35
        XCTAssertEqual(task.status, 0)
        // A stale revision from another writer is reported with the current number.
        let r = ServiceReplyError.revisionConflict(current: 9)
        XCTAssertEqual(Format.describe(r), "the configuration changed meanwhile (now revision 9); run the command again")
    }

    // MARK: profiles and groups
    func testProfileListActivateDeactivate() async {
        let s = service()
        let v36 = await invoke(["profile"], service: s)
        let list = v36
        XCTAssertEqual(list.status, 0)
        XCTAssertTrue(list.out.contains("home") && list.out.contains("Cafe") && list.out.contains("silentDeny"), list.out)
        let v37 = await invoke(["profile", "-a", "cafe"], service: s)
        let a = v37
        XCTAssertEqual(a.out, "Activated profile Cafe (cafe)\n")
        XCTAssertEqual(s.activeProfileID, "cafe")
        let v38 = await invoke(["profile"], service: s)
        let marked = v38
        XCTAssertTrue(marked.out.contains("*  cafe"), marked.out)
        let v39 = await invoke(["profile", "--activate", "HOME"], service: s)
        let byName = v39
        XCTAssertEqual(s.activeProfileID, "home")
        XCTAssertEqual(byName.status, 0)
        let v40 = await invoke(["profile", "-d"], service: s)
        let d = v40
        XCTAssertEqual(d.out, "Deactivated all profiles\n")
        XCTAssertNil(s.activeProfileID)
        let v41 = await invoke(["profile", "-a", "work"], service: s)
        let unknown = v41
        XCTAssertEqual(unknown.status, 1)
        let v42 = await invoke(["profile", "-a", "home", "-d"], service: s)
        let both = v42
        XCTAssertEqual(both.status, 2)
        let v43 = await invoke(["profile", "-j"], service: s)
        let json = v43
        XCTAssertTrue(json.out.contains("\"active\" : false"))
    }
    func testRuleGroupListEnableDisable() async {
        let s = service()
        let list = await invoke(["rulegroup"], service: s)
        XCTAssertTrue(
            list.out.contains("enabled") && list.out.contains("blocklist") && list.out.contains("Ad Blocklist") && list.out.contains("disabled"), list.out)
        let v44 = await invoke(["rulegroup", "-e", "Apple Apps", "-d", "blk"], service: s)
        let e = v44
        XCTAssertEqual(e.status, 0, e.err)
        XCTAssertTrue(e.out.contains("Enabled Apple Apps") && e.out.contains("Disabled Ad Blocklist"), e.out)
        let groups = s.configuration.policy.groups ?? []
        XCTAssertEqual(groups.first { $0.id == "apple" }?.enabled, true)
        XCTAssertEqual(groups.first { $0.id == "blk" }?.enabled, false)
        XCTAssertEqual(s.calls, ["updateConfiguration(7)"], "one request for both changes")
        let v45 = await invoke(["rulegroup", "-e", "apple"], service: s)
        let again = v45
        XCTAssertTrue(again.out.contains("already enabled"))
        XCTAssertEqual(s.calls.count, 1)
        let before = s.revision
        let v46 = await invoke(["rulegroup", "-e", "apple", "-d", "ghost"], service: s)
        let unknown = v46
        XCTAssertEqual(unknown.status, 1)
        XCTAssertEqual(s.revision, before)
        let v47 = await invoke(["rulegroup", "-e", "apple", "-d", "apple"], service: s)
        let clash = v47
        XCTAssertEqual(clash.status, 2)
    }

    func testRuleGroupCanBeSwitchedOffInOneProfileOnly() async {
        let s = service()
        let off = await invoke(["rulegroup", "--profile", "Cafe", "-d", "blk"], service: s)
        XCTAssertEqual(off.status, 0, off.err)
        XCTAssertTrue(off.out.contains("is off in Cafe"), off.out)
        let group = s.configuration.policy.groups?.first { $0.id == "blk" }
        XCTAssertEqual(group?.enabled, true, "the global switch is untouched")
        XCTAssertEqual(group?.disabledInProfiles, ["cafe"])
        let list = await invoke(["rulegroup"], service: s)
        XCTAssertTrue(list.out.contains("OFF IN") && list.out.contains("Cafe"), list.out)
        let again = await invoke(["rulegroup", "--profile", "cafe", "-d", "blk"], service: s)
        XCTAssertTrue(again.out.contains("already is off"), again.out)
        let on = await invoke(["rulegroup", "--profile", "Cafe", "-e", "blk"], service: s)
        XCTAssertTrue(on.out.contains("applies again in Cafe"), on.out)
        XCTAssertNil(s.configuration.policy.groups?.first { $0.id == "blk" }?.disabledInProfiles)
        let unknown = await invoke(["rulegroup", "--profile", "Office", "-d", "blk"], service: s)
        XCTAssertNotEqual(unknown.status, 0)
    }

    // MARK: subscriptions
    func testUpdateRuleGroupsSelectsAndReportsFailures() async {
        let s = service()
        func info(_ id: String, group: String, kind: SubscriptionKindWire = .ruleGroup, active: Bool = true) -> SubscriptionInfo {
            SubscriptionInfo(
                descriptor: SubscriptionDescriptor(id: id, url: "https://example.com/\(id)", kind: kind, groupID: group, active: active), phase: .upToDate)
        }
        s.subs = [
            info("apple-apps", group: "apple"), info("thirdparty", group: "tp"), info("ads", group: "blk", kind: .blocklist),
            info("off", group: "x", active: false)
        ]
        let v48 = await invoke(["update-rule-groups"], service: s)
        let all = v48
        XCTAssertEqual(all.status, 0, all.err)
        XCTAssertEqual(s.calls, ["updateSubscription(apple-apps,false)", "updateSubscription(thirdparty,false)"])
        XCTAssertTrue(all.out.contains("apple-apps: updated"))
        let v49 = await invoke(["update-rule-groups", "-a"], service: s)
        let a = v49
        XCTAssertEqual(a.out.components(separatedBy: "\n").filter { $0.contains(":") }.count, 1)
        let t = await invoke(["update-rule-groups", "-t", "-b", "--force"], service: s)
        XCTAssertTrue(t.out.contains("thirdparty") && t.out.contains("ads") && !t.out.contains("apple-apps"), t.out)
        XCTAssertTrue(s.calls.contains("updateSubscription(ads,true)"))
        s.updateOutcomes["thirdparty"] = .failed
        let v50 = await invoke(["update-rule-groups", "-t"], service: s)
        let f = v50
        XCTAssertEqual(f.status, 1)
        XCTAssertTrue(f.out.contains("failed - HTTP 500"))
        XCTAssertTrue(f.err.contains("1 of 1"))
        s.subs = []
        let v51 = await invoke(["update-rule-groups"], service: s).out
        XCTAssertTrue(v51.contains("No matching"))
    }
    func testUpdateRuleGroupsSetsTheScheduleOfNamedLists() async {
        let s = service()
        s.subs = [
            SubscriptionInfo(descriptor: SubscriptionDescriptor(id: "ads", url: "https://example.com/ads", kind: .blocklist, groupID: "blk"), phase: .upToDate),
            SubscriptionInfo(descriptor: SubscriptionDescriptor(id: "tp", url: "https://example.com/tp", kind: .ruleGroup, groupID: "tp"), phase: .upToDate)
        ]
        let monthly = await invoke(["update-rule-groups", "--schedule", "monthly", "ads"], service: s)
        XCTAssertEqual(monthly.status, 0, monthly.err)
        XCTAssertTrue(monthly.out.contains("ads: monthly"), monthly.out)
        XCTAssertEqual(s.calls, ["setSubscriptionSchedule(ads,2592000)"])
        XCTAssertEqual(s.subs[0].descriptor.updateIntervalSeconds, 2_592_000)
        let bad = await invoke(["update-rule-groups", "--schedule", "daily", "ads"], service: s)
        XCTAssertNotEqual(bad.status, 0)
        let unknown = await invoke(["update-rule-groups", "--schedule", "manual", "nothing"], service: s)
        XCTAssertNotEqual(unknown.status, 0)
    }

    // MARK: restrictions
    func testRestrictionsReportsSettingsAndOrigin() async throws {
        let s = service()
        s.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false,"allowGlobalRuleEditing":true}}}"#.utf8)
        let direct = await invoke(["restrictions"], service: s)
        XCTAssertTrue(
            direct.out.contains("Writing from this client:      allowed by settings") && direct.out.contains("Allow terminal access:         off")
                && direct.out.contains("Allow global rule editing:     on"), direct.out)
        XCTAssertTrue(direct.out.contains("members of the 'admin' group"), "the default writers come from the service's table")
        let terminal = await invoke(["restrictions"], service: s, origin: .terminal)
        XCTAssertTrue(terminal.out.contains("refused by the service") && terminal.out.contains("matching setting is off"), terminal.out)
        let json = await invoke(["restrictions", "-j"], service: s, origin: .terminal)
        let report = try JSONDecoder().decode(SettingsCommands.Report.self, from: Data(json.out.utf8))
        XCTAssertEqual(report.userID, 501)
        XCTAssertTrue(report.writesBlockedByOrigin)
        XCTAssertEqual(report.clientOrigin, "terminal")
        s.settingsData = Data(#"{"allowCommandLineAccess":true}"#.utf8)
        let v52 = await invoke(["restrictions"], service: s, origin: .terminal).out
        XCTAssertTrue(v52.contains("allowed by settings"))
        XCTAssertEqual(s.calls, [], "restrictions never writes")
    }

    /// The service says whether the caller is a configuration writer; the command reports it rather than guessing.
    func testRestrictionsReportsTheServicesWriterStanding() async throws {
        let s = service()
        let older = await invoke(["restrictions"], service: s).out
        XCTAssertTrue(older.contains("Configuration writer:          not reported by the service"), older)
        s.callerIsWriter = false
        let user = await invoke(["restrictions"], service: s).out
        XCTAssertTrue(user.contains("Configuration writer:          no") && user.contains("Writing from this client:      own rules only"), user)
        XCTAssertTrue(user.contains("does not count this user as one"), user)
        s.callerIsWriter = true
        let writer = await invoke(["restrictions"], service: s).out
        XCTAssertTrue(writer.contains("Configuration writer:          yes") && writer.contains("Writing from this client:      allowed\n"), writer)
        let json = await invoke(["restrictions", "-j"], service: s)
        XCTAssertEqual(try JSONDecoder().decode(SettingsCommands.Report.self, from: Data(json.out.utf8)).isWriter, true)
    }

    // MARK: log and log-traffic
    func testLogFiltersWindowAndFormats() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let s = service()
        s.records = [
            Wire.record(
                "f1", path: "/usr/bin/curl", host: "example.com", verdict: .allowed, rule: "r3", at: now.addingTimeInterval(-60), sent: 100, received: 2048),
            Wire.record(
                "f2", path: "/Applications/Safari.app/x", host: nil, address: "198.51.100.9", verdict: .denied, rule: "r1", at: now.addingTimeInterval(-120)),
            Wire.record("f3", path: "/usr/bin/curl", host: "old.example.com", verdict: .allowed, rule: nil, at: now.addingTimeInterval(-7200))
        ]
        let v53 = await invoke(["log"], service: s, now: now)
        let r = v53
        XCTAssertEqual(r.status, 0, r.err)
        let lines = r.out.split(separator: "\n")
        XCTAssertEqual(lines.count, 2, "the 2 h old entry is outside the default 10 minutes")
        XCTAssertTrue(lines[0].contains("denied") && lines[0].contains("198.51.100.9:443") && lines[0].contains("rule=r1"), "\(lines[0])")
        XCTAssertTrue(lines[1].contains("allowed") && lines[1].contains("example.com:443") && lines[1].contains("recv=2.0 KiB"), "\(lines[1])")
        let v54 = await invoke(["log", "-l", "3h"], service: s, now: now).out.split(separator: "\n")
        XCTAssertEqual(v54.count, 3)
        let v55 = await invoke(["log", "-l", "3h", "--process", "safari"], service: s, now: now).out.split(separator: "\n")
        XCTAssertEqual(v55.count, 1)
        let v56 = await invoke(["log", "-l", "3h", "--outcome", "denied"], service: s, now: now).out.split(separator: "\n")
        XCTAssertEqual(v56.count, 1)
        let v57 = await invoke(["log", "-l", "3h", "--host", "old."], service: s, now: now).out.split(separator: "\n")
        XCTAssertEqual(v57.count, 1)
        let v58 = await invoke(["log", "-l", "3h", "--rule", "r3"], service: s, now: now).out.split(separator: "\n")
        XCTAssertEqual(v58.count, 1)
        let v59 = await invoke(["log", "--outcome", "maybe"], service: s, now: now).status
        XCTAssertEqual(v59, 2)
        let v60 = await invoke(["log", "-l", "soon"], service: s, now: now).status
        XCTAssertEqual(v60, 2)
        let j = await invoke(["log", "-j", "-l", "3h"], service: s, now: now)
        let decoder = WireCoding.decoder
        let entries = try decoder.decode([LogCommands.LogEntry].self, from: Data(j.out.utf8))
        XCTAssertEqual(entries.map(\.flowID), ["f3", "f2", "f1"])
        XCTAssertEqual(entries.last?.bytesReceived, 2048)
        XCTAssertEqual(entries[1].outcome, "denied")
    }
    func testLogStreamPrintsOnlyNewEntries() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let s = service()
        let sleeps = SleepLog()
        s.records = [Wire.record("f1", path: "/a", host: "a.example", verdict: .allowed, rule: nil, at: now.addingTimeInterval(-5))]
        let out = BufferSink()
        let err = BufferSink()
        let env = makeEnvironment(s, now: now, out: out, err: err, sleeps: sleeps)
        // After the first poll the fake gains a record, as a live service would.
        sleeps.onSleep = { n in
            if n == 1 { s.records.append(Wire.record("f2", path: "/b", host: "b.example", verdict: .denied, rule: "r1", at: now.addingTimeInterval(-1))) }
        }
        let status = await CLI.run(["log", "-s", "--count", "3", "--interval", "0.5"], env: env)
        XCTAssertEqual(status, 0, err.text)
        XCTAssertEqual(out.text.split(separator: "\n").count, 2, out.text)
        XCTAssertEqual(sleeps.intervals, [0.5, 0.5])
    }
    func testLogTrafficTotalsRangeFiltersAndPaging() async throws {
        let s = service()
        let v61 = await invoke(["log-traffic"], service: s)
        let totals = v61
        XCTAssertTrue(totals.out.contains("Totals: in 1.5 KiB, out 500 B, 4 connections (3 allowed, 1 denied), 2 active"), totals.out)
        s.rows = (0..<7).map { (i: Int) -> TrafficConnectionRow in
            let first: Int64 = 1_793_100_000 + Int64(i) * 100
            let closed: Int64? = i == 6 ? nil : 1_793_100_060
            return Wire.row(
                "c\(i)", outcome: i % 2 == 0 ? "allowed" : "denied", first: first, last: first + 50, closed: closed, bytesIn: UInt64(i) * 1000, bytesOut: 10,
                rule: i == 3 ? "r1" : nil)
        }
        let r = await invoke(["log-traffic", "-b", "2026-10-27 10:00:00"], service: s)
        XCTAssertEqual(r.status, 0, r.err)
        let q = try XCTUnwrap(s.lastQuery())
        XCTAssertEqual(q.seenSince, 1_793_095_200)
        XCTAssertNil(q.seenUntil)
        XCTAssertEqual(q.sort, .firstSeenAscending)
        let bounded = await invoke(
            [
                "log-traffic", "-b", "2026-10-27 00:00:00", "-e", "2026-10-28 00:00:00", "--outcome", "denied", "--rule", "r1", "--min-bytes", "5", "--process",
                "curl", "--host", "example"
            ], service: s)
        XCTAssertEqual(bounded.out.split(separator: "\n").count, 1, bounded.out)
        let b = try XCTUnwrap(s.lastQuery())
        XCTAssertNil(b.seenUntil, "the end date is applied to the last time seen by the CLI, not sent as a first-seen bound")
        XCTAssertEqual(b.outcome, .denied)
        XCTAssertEqual(b.ruleID, "r1")
        XCTAssertEqual(b.minTotalBytes, 5)
        XCTAssertEqual(b.process, "curl")
        XCTAssertEqual(b.hostContains, "example")
        let v62 = await invoke(["log-traffic", "-b", "2026-10-27", "--limit", "3"], service: s)
        let limited = v62
        XCTAssertEqual(limited.out.split(separator: "\n").count, 3)
        let j = await invoke(["log-traffic", "-b", "2026-10-27", "-j"], service: s)
        XCTAssertEqual(try WireCoding.decoder.decode([TrafficConnectionRow].self, from: Data(j.out.utf8)).count, 7)
        XCTAssertTrue(r.out.contains("(open)"))
        for bad in [
            ["-b", "yesterday"], ["-e", "2026-01-01 00:00:00", "-b", "2026-02-01 00:00:00"], ["-s", "-e", "2026-01-01"], ["--limit", "0", "-b", "2026-01-01"]
        ] {
            let v63 = await invoke(["log-traffic"] + bad, service: s).status
            XCTAssertEqual(v63, 2, "\(bad)")
        }
    }
    func testLogTrafficRankingAndStream() async throws {
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        let s = service()
        s.ranks = [Wire.make(["name": "/usr/bin/curl", "totals": Wire.totals(2048, 100, 5, 4, 1)] as [String: Any]) as TrafficRank]
        let top = await invoke(["log-traffic", "--top", "process", "--limit", "5", "-b", "2026-10-27 12:00:00"], service: s, now: now)
        XCTAssertTrue(top.out.contains("/usr/bin/curl") && top.out.contains("2.0 KiB"), top.out)
        XCTAssertEqual(s.topQueries.last?.dimension, .process)
        XCTAssertEqual(s.topQueries.last?.limit, 5)
        XCTAssertEqual(s.topQueries.last?.windowSeconds, 1_793_200_000 - 1_793_102_400)
        let v64 = await invoke(["log-traffic", "--top", "color"], service: s).status
        XCTAssertEqual(v64, 2)

        s.rows = [Wire.row("c1", first: 1_793_199_990, last: 1_793_199_995, bytesIn: 10)]
        let sleeps = SleepLog()
        let out = BufferSink()
        let env = makeEnvironment(s, now: now, out: out, sleeps: sleeps)
        sleeps.onSleep = { n in if n == 1 { s.rows[0] = Wire.row("c1", first: 1_793_199_990, last: 1_793_199_999, bytesIn: 500) } }
        let status = await CLI.run(["log-traffic", "-s", "--count", "3"], env: env)
        XCTAssertEqual(status, 0)
        XCTAssertEqual(out.text.split(separator: "\n").count, 2, "printed once, then again when its bytes changed, then not again: \(out.text)")
    }

    /// BUG-CLI-06: `--end-date` means last seen before the time, as its help says. A connection that started before the end and was
    /// still active after it is left out; one that ended before it stays.
    func testEndDateMeansLastSeenBefore() async throws {
        let s = service()
        let end: Int64 = 1_793_145_600  // 2026-10-28 00:00:00 UTC
        s.rows = [
            Wire.row("early", host: "early.example", first: end - 3600, last: end - 60),
            Wire.row("spanning", host: "spanning.example", first: end - 600, last: end + 600),
            Wire.row("late", host: "late.example", first: end + 10, last: end + 20)
        ]
        let r = await invoke(["log-traffic", "-b", "2026-10-27 00:00:00", "-e", "2026-10-28 00:00:00"], service: s)
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertTrue(r.out.contains("early.example:443"), r.out)
        XCTAssertFalse(r.out.contains("spanning.example") || r.out.contains("late.example"), r.out)
        XCTAssertNil(try XCTUnwrap(s.lastQuery()).seenUntil)
    }

    /// BUG-CLI-03: a stream with an old `--begin-date` still shows a connection that starts after 500 older ones. The newest activity
    /// is asked for first, so the new connection is on the first page.
    func testStreamShowsANewConnectionBehindOlderOnes() async {
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        let s = service()
        let base: Int64 = 1_793_110_000
        s.rows = (0..<600).map { (i: Int) -> TrafficConnectionRow in
            Wire.row("old\(i)", host: "old\(i).example", first: base + Int64(i), last: base + Int64(i))
        }
        let sleeps = SleepLog()
        let out = BufferSink()
        let env = makeEnvironment(s, now: now, out: out, sleeps: sleeps)
        sleeps.onSleep = { n in
            if n == 1 { s.rows.append(Wire.row("fresh", host: "fresh.example", first: 1_793_199_990, last: 1_793_199_995)) }
        }
        let status = await CLI.run(["log-traffic", "-s", "-b", "2026-10-27 12:00:00", "--count", "2"], env: env)
        XCTAssertEqual(status, 0)
        XCTAssertEqual(out.text.split(separator: "\n").count, 601, "600 older connections, then only the new one")
        XCTAssertTrue(out.text.contains("fresh.example:443"), out.text)
    }

    /// BUG-CLI-04: the totals and `--top` do not use the list filters, so those options are refused rather than ignored.
    func testTotalsAndRankingRefuseTheOptionsTheyIgnore() async {
        let s = service()
        let refused: [[String]] = [
            ["log-traffic", "--top", "host", "--process", "Safari"], ["log-traffic", "--top", "process", "--min-bytes", "5", "-b", "2026-10-27"],
            ["log-traffic", "--top", "process", "-s", "-b", "2026-10-27"], ["log-traffic", "--outcome", "denied"],
            ["log-traffic", "--limit", "5"], ["log-traffic", "-e", "2026-10-28 00:00:00"], ["log-traffic", "--group-by", "country"]
        ]
        for args in refused {
            let r = await invoke(args, service: s)
            XCTAssertEqual(r.status, 2, "\(args): \(r.err)")
            XCTAssertTrue(r.err.contains("does not apply") || r.err.contains("needs --geo"), r.err)
        }
        XCTAssertTrue(s.topQueries.isEmpty && s.queries.isEmpty && s.calls.isEmpty)
        let ranked = await invoke(["log-traffic", "--top", "process", "--limit", "5", "-b", "2026-10-27"], service: s)
        XCTAssertEqual(ranked.status, 0, ranked.err)
        XCTAssertEqual(s.topQueries.last?.limit, 5)
    }

    /// `log-traffic --geo` prints the service's map summary, one row per place or per country, and sends the process and outcome
    /// filters and the window. Without a geolocation database the note goes to standard error.
    func testGeoSummaryPrintsPlacesAndSendsItsQuery() async throws {
        let s = service()
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        let groups: [[String: Any]] = [
            [
                "key": "DE|Brandenburg|Potsdam", "location": ["kind": "located", "countryCode": "DE", "region": "Brandenburg", "city": "Potsdam"],
                "connections": 4, "activeConnections": 1, "allowed": 3, "denied": 1, "bytesIn": 2048, "bytesOut": 100, "lastSeen": 1_793_199_000
            ],
            [
                "key": "local", "location": ["kind": "localNetwork"], "connections": 2, "activeConnections": 0, "allowed": 2, "denied": 0,
                "bytesIn": 10, "bytesOut": 10, "lastSeen": 1_793_198_000
            ]
        ]
        let summary: [String: Any] = [
            "windowSeconds": 7200, "groupBy": "location", "groups": groups, "totalConnections": 6, "truncated": false,
            "databaseAvailable": false, "attribution": "Geo data: test"
        ]
        s.geo = Wire.make(summary) as TrafficGeoSummary
        let r = await invoke(
            ["log-traffic", "--geo", "--outcome", "allowed", "--process", "curl", "-b", "2026-10-27 12:00:00"], service: s, now: now)
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertTrue(r.out.contains("Potsdam, Brandenburg, DE") && r.out.contains("Local network"), r.out)
        XCTAssertTrue(r.out.contains("6 connections in the last 7200 seconds.") && r.out.contains("Geo data: test"), r.out)
        XCTAssertTrue(r.err.contains("no geolocation database"), r.err)
        let q = try XCTUnwrap(s.geoQueries.last)
        XCTAssertEqual(q.windowSeconds, 1_793_200_000 - 1_793_102_400)
        XCTAssertEqual(q.groupBy, .location)
        XCTAssertEqual(q.outcome, .allowed)
        XCTAssertEqual(q.process, "curl")
        XCTAssertEqual(q.limit, 500)
        let country = await invoke(["log-traffic", "--geo", "--group-by", "country", "--json"], service: s, now: now)
        XCTAssertEqual(country.status, 0, country.err)
        XCTAssertEqual(try XCTUnwrap(s.geoQueries.last).windowSeconds, 3600, "the last hour by default")
        XCTAssertEqual(try XCTUnwrap(s.geoQueries.last).groupBy, .country)
        XCTAssertTrue(country.out.contains("\"groupBy\""), country.out)
        let none: [String: Any] = [
            "windowSeconds": 3600, "groupBy": "location", "groups": [] as [Any], "totalConnections": 0, "truncated": false, "databaseAvailable": true
        ]
        s.geo = Wire.make(none) as TrafficGeoSummary
        let empty = await invoke(["log-traffic", "--geo"], service: s, now: now)
        XCTAssertTrue(empty.out.contains("No connections in this window."), empty.out)
        for bad in [
            ["--geo", "--host", "example"], ["--geo", "--top", "process"], ["--geo", "--stream"], ["--geo", "--limit", "5000"],
            ["--geo", "--group-by", "city"], ["--geo", "-b", "2000-01-01"], ["--geo", "--interval", "5"]
        ] {
            let v = await invoke(["log-traffic"] + bad, service: s, now: now).status
            XCTAssertEqual(v, 2, "\(bad)")
        }
    }

    /// BUG-CLI-02 at the place it is read: a code hash is 40 ASCII hex digits. Other text is a usage error, not a crash, and a pair
    /// such as `+f` is refused rather than read as a byte.
    func testCodeHashMustBeFortyASCIIHexDigits() throws {
        XCTAssertEqual(try ServiceConnector.codeHashBytes(String(repeating: "ab", count: 20)).count, 20)
        for bad in [
            String(repeating: "a", count: 38) + "é", "+f" + String(repeating: "0", count: 38), String(repeating: "a", count: 39), ""
        ] {
            XCTAssertThrowsError(try ServiceConnector.codeHashBytes(bad), bad) { error in
                XCTAssertEqual(error as? CLIError, CLIError.usage("--code-hash needs 40 hex digits"))
            }
        }
        var options = ConnectionOptions()
        options.serviceName = "local.openconnection.policy.agent"
        options.codeHash = String(repeating: "a", count: 38) + "é"
        XCTAssertThrowsError(try ServiceConnector.makeConfiguration(options))
    }

    /// BUG-CLI-05: a global cluster that ends in a valued option takes the next argument, as `-u root` does.
    func testGlobalClusterEndingInAValuedOptionTakesItsValue() async {
        let s = service()
        let version = await invoke(["-vu", "root", "log-traffic"], service: s)
        XCTAssertEqual(version.status, 0, version.err)
        XCTAssertTrue(version.out.hasPrefix(CLI.version), version.out)
        let missing = await invoke(["-vu"], service: s)
        XCTAssertEqual(missing.status, 2)
        XCTAssertTrue(missing.err.contains("option -u needs a value"), missing.err)
    }

    // MARK: unsupported commands
    func testUnsupportedCommandsExitWithThreeAndSayWhy() async {
        let s = service()
        let c = await invoke(["capture-traffic", "/usr/bin/curl", "-p", "out.pcap"], service: s)
        XCTAssertEqual(c.status, 3)
        XCTAssertTrue(c.err.contains("not supported") && c.err.contains("no packet capture"))
        let v65 = await invoke(["capture-traffic"], service: s).status
        XCTAssertEqual(v65, 2, "arguments are still checked")
        XCTAssertTrue(s.calls.isEmpty)
        let v68 = await invoke(["capture-traffic", "--help"], service: s).out
        XCTAssertTrue(v68.contains("Not supported"))
    }
    // MARK: errors
    func testServiceErrorsAreExplainedAndExitOne() async {
        for (error, text) in [
            (AgentClientError.disconnected, "closed the connection"), (.timedOut, "did not answer"), (.service(.unauthorized), "not authorised"),
            (.service(.unavailable), "does not provide"), (.service(.invalid("bad")), "refused the request: bad"),
            (.service(.revisionConflict(current: 3)), "revision 3")
        ] {
            XCTAssertTrue(Format.describe(error).contains(text), "\(error)")
        }
        let s = service()
        s.failNextUpdateWith = .storageFailure
        let v71 = await invoke(["rulegroup", "-e", "apple"], service: s)
        let r = v71
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.err.contains("could not save"))
    }
}
