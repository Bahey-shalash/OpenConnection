import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// The preference commands and `restrictions`.
struct SettingsCommandsTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    @Test("preferences list read write remove")
    func preferencesListReadWriteRemove() async throws {
        let s = service()
        s.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false},"alert":{"timeoutSeconds":30}},"name":"x"}"#.utf8)
        let list = await invoke(["list-preferences"], service: s)
        #expect(list.out == "name = x\nsettings.alert.timeoutSeconds = 30\nsettings.security.allowTerminalAccess = false\n")
        let v24 = await invoke(["list-preferences", "-u"], service: s)
        let user = v24
        #expect(user.out == "")
        #expect(user.err.contains("machine-wide"))
        let v25 = await invoke(["list-preferences", "-g", "-u"], service: s)
        let both = v25
        #expect(both.status == 2)
        let v26 = await invoke(["read-preference", "settings.alert.timeoutSeconds"], service: s)
        let one = v26
        #expect(one.out == "30\n")
        let v27 = await invoke(["read-preference", "name", "settings.security.allowTerminalAccess"], service: s)
        let many = v27
        #expect(many.out == "name = x\nsettings.security.allowTerminalAccess = false\n")
        let v28 = await invoke(["read-preference", "-j", "name"], service: s)
        let json = v28
        #expect(json.out == "\"x\"\n")
        let v29 = await invoke(["read-preference", "nope"], service: s)
        let missing = v29
        #expect(missing.status == 1)
        #expect(missing.err.contains("nope"))
        let v30 = await invoke(["read-preference"], service: s)
        let noKey = v30
        #expect(noKey.status == 2)

        let w = await invoke(["write-preference", "settings.alert.timeoutSeconds", "45"], service: s)
        #expect(w.status == 0, "\(w.err)")
        #expect(try JSONValue.parse(s.settingsData).lookup("settings.alert.timeoutSeconds") == .number(45))
        #expect(s.settingsRevision == 1)
        _ = await invoke(["write-preference", "-s", "label", "123"], service: s)
        #expect(try JSONValue.parse(s.settingsData).lookup("label") == .string("123"))
        _ = await invoke(["write-preference", "newflag", "true"], service: s)
        #expect(try JSONValue.parse(s.settingsData).lookup("newflag") == .bool(true))
        let v31 = await invoke(["write-preference", "-r", "name"], service: s)
        let rm = v31
        #expect(rm.status == 0)
        #expect(try JSONValue.parse(s.settingsData).lookup("name") == nil)
        let v32 = await invoke(["write-preference", "-r", "name"], service: s)
        let rmMissing = v32
        #expect(rmMissing.status == 1)
        let v33 = await invoke(["write-preference", "k"], service: s)
        let noValue = v33
        #expect(noValue.status == 2)
        let v34 = await invoke(["write-preference", "-r", "k", "v"], service: s)
        let both2 = v34
        #expect(both2.status == 2)
    }

    private static let stored =
        ##"{"schema":1,"settings":{"general":{"blockAllTraffic":false,"filterFailMode":"allow"},"##
        + ##""alert":{"timeoutSeconds":20},"monitor":{"myLocation":{"latitude":47}},"apps":["a"]}}"##

    /// The app reads a setting only in its own kind: with another one it cannot read the settings at all, and the service ignores the value.
    @Test(
        "a value of another kind than the stored one is refused",
        arguments: [
            ["settings.general.blockAllTraffic", "yes"], ["-s", "settings.general.blockAllTraffic", "true"],
            ["settings.general.blockAllTraffic", "1"], ["settings.general.filterFailMode", "true"], ["settings.alert.timeoutSeconds", "2.5"],
            ["settings.alert.timeoutSeconds", "soon"], ["settings.apps", "a"], ["settings.apps", #"{"a":1}"#], ["settings.general", "true"]
        ])
    func aValueOfAnotherKindIsRefused(arguments: [String]) async {
        let s = service()
        s.settingsData = Data(Self.stored.utf8)
        let run = await invoke(["write-preference"] + arguments, service: s)
        #expect(run.status == 1, "\(run.out)")
        #expect(run.err.contains("nothing changed"), "\(run.err)")
        #expect(s.settingsRevision == 0)
    }

    @Test(
        "a value of the stored kind, null and a key with nothing stored are written",
        arguments: [
            ["settings.general.blockAllTraffic", "true"], ["settings.general.blockAllTraffic", "null"],
            ["settings.general.filterFailMode", "denyOnOverload"], ["settings.alert.timeoutSeconds", "45"],
            ["settings.monitor.myLocation.latitude", "47.3"], ["settings.apps", #"["b","c"]"#], ["settings.general.filterResumesAt", "2026-07-01T10:00:00Z"]
        ])
    func aValueOfTheStoredKindIsWritten(arguments: [String]) async {
        let s = service()
        s.settingsData = Data(Self.stored.utf8)
        let run = await invoke(["write-preference"] + arguments, service: s)
        #expect(run.status == 0, "\(run.err)")
        #expect(s.settingsRevision == 1)
    }

    /// What is stored may itself be wrong, from an earlier version or a hand-made file: it has to be correctable.
    @Test(
        "a stored value of the wrong kind is corrected by the right one and by nothing else",
        arguments: [
            ("settings.general.blockAllTraffic", #""yes""#, "true", "no"), ("settings.alert.timeoutSeconds", "2.5", "20", "3.5"),
            ("settings.monitor.additionalLocalRanges", #""10.0.0.0/8""#, #"["10.0.0.0/8"]"#, "192.0.2.0/24"),
            ("settings.general.filterResumesAt", #""soon""#, "2026-07-01T10:00:00Z", "later"),
            ("settings.general", "true", #"{"blockAllTraffic":false}"#, #"{"blockAllTraffic":"no"}"#)
        ])
    func aStoredValueOfTheWrongKindIsCorrected(key: String, stored: String, right: String, wrong: String) async throws {
        let s = service()
        var settings = OpenConnectionCLI.JSONValue.object([:])
        settings.set(key, to: try JSONValue.parse(Data(stored.utf8)))
        s.settingsData = settings.encoded()
        let refused = await invoke(["write-preference", key, wrong], service: s)
        #expect(refused.status == 1 && refused.err.contains("nothing changed"), "\(refused.out)\(refused.err)")
        #expect(s.settingsRevision == 0)
        let corrected = await invoke(["write-preference", key, right], service: s)
        #expect(corrected.status == 0, "\(corrected.err)")
        #expect(try JSONValue.parse(s.settingsData).lookup(key) == OpenConnectionCLI.JSONValue.fromCommandLine(right, forceString: false))
    }

    @Test(
        "a setting of the app takes only its own kind while nothing is stored",
        arguments: [["settings.general.blockAllTraffic", "yes"], ["settings.dns.dnsBlocking", "0"], ["settings.alert.timeoutSeconds", "1.5"]])
    func aSettingWithNothingStoredTakesItsOwnKind(arguments: [String]) async {
        let s = service()
        let run = await invoke(["write-preference"] + arguments, service: s)
        #expect(run.status == 1, "\(run.out)")
        #expect(s.settingsData.isEmpty)
    }

    /// The app reads all settings or none, so a wrong value deep inside costs them all.
    @Test(
        "a wrong part of a setting, a number out of range and a group without what the app needs are refused",
        arguments: [
            ["settings.dns.primary", #"{"port":"x"}"#], ["settings.dns.primary.port", "70000"], ["settings.dns.disabledInProfiles", "[1]"],
            ["settings.dns.exceptions", #"[{"domain":"a.b"}]"#], ["settings.dns.profileResolvers.p", "{}"], ["settings.dns.profileResolvers", #"{"p":null}"#],
            ["settings.monitor.myLocation", "{}"], ["settings.monitor.myLocation.latitude", "47"], ["settings.monitor.myLocation.latitude", "abc"],
            ["settings.monitor.additionalLocalRanges", "[null]"], ["settings.alert.timeoutSeconds", "1e30"], ["settings.hotKeys.monitor", #"{"key":"x"}"#],
            ["settings.hotKeys.monitor", #"{"keyCode":-1,"modifiers":768}"#], ["settings", "null"]
        ])
    func aWrongPartIsRefused(arguments: [String]) async {
        let s = service()
        let run = await invoke(["write-preference"] + arguments, service: s)
        #expect(run.status == 1 && run.err.contains("nothing changed"), "\(run.out)\(run.err)")
        #expect(s.settingsData.isEmpty)
    }

    @Test(
        "a whole group, its parts and a part that is not needed are written",
        arguments: [
            ["settings.dns.primary.port", "853"], ["settings.dns.secondary", "null"], ["settings.dns.primary", #"{"host":"dns.example.net","port":null}"#],
            ["settings.dns.exceptions", #"[{"id":"1","domain":"a.example.com","plainServer":""}]"#], ["settings.dns.disabledInProfiles", #"["p"]"#],
            ["settings.dns.profileResolvers.p", #"{"primary":{"preset":"Quad9"}}"#], ["settings.monitor.additionalLocalRanges", "[]"],
            ["settings.monitor.myLocation", #"{"latitude":47.3,"longitude":8.5,"name":"Home"}"#], ["-r", "settings.monitor.myLocation"],
            ["settings.monitor.myLocation.name", "Work"], ["settings.hotKeys.monitor", #"{"keyCode":46,"modifiers":768}"#]
        ])
    func aRightPartIsWritten(arguments: [String]) async {
        let s = service()
        s.settingsData = Data(#"{"settings":{"monitor":{"myLocation":{"latitude":1,"longitude":2,"name":"Here"}}}}"#.utf8)
        #expect(await invoke(["write-preference"] + arguments, service: s).status == 0)
        let run = await invoke(["write-preference", "-r", "settings.monitor.myLocation.name"], service: s)
        #expect(run.status == 1, "the place cannot be read without its name")
    }

    /// The app's tests read the same file: `PreferenceKindsTests` holds it against the app's own type.
    @Test("the kinds are those the app's tests check")
    func theKindsAreThoseTheAppChecks() throws {
        struct Table: Encodable {
            var kinds: [String: String]
            var required: [String]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let table = Table(kinds: PreferenceKinds.known.mapValues { "\($0)" }, required: PreferenceKinds.required.sorted())
        try GoldenFile.expectBytes(encoder.encode(table), "PreferenceKinds", "kinds.json")
    }

    @Test("a key the app does not have is judged by its value, and the refusal says how to clear it")
    func anUnknownKeySaysHowToClearIt() async {
        let s = service()
        s.settingsData = Data(#"{"note":"yes"}"#.utf8)
        let run = await invoke(["write-preference", "note", "true"], service: s)
        #expect(run.status == 1)
        #expect(run.err.contains("write-preference --remove note"), "\(run.err)")
    }

    /// The app keeps its settings close under the service's limit, so one long value can be enough.
    @Test("a value that makes the settings too large is refused by name")
    func tooLargeSettingsAreRefusedByName() async {
        let s = service()
        let run = await invoke(["write-preference", "note", String(repeating: "a", count: ConfigurationWire.maximumSettingsBytes)], service: s)
        #expect(run.status == 1)
        #expect(run.err.contains("\(ConfigurationWire.maximumSettingsBytes)") && run.err.contains("nothing changed"), "\(run.err)")
        #expect(s.settingsData.isEmpty)
    }

    /// The fail mode (owner decision 1) is a preference like any other: `settings.general.filterFailMode`, read by the service.
    @Test("the fail mode is written and read as a preference")
    func theFailModeIsWrittenAndReadAsAPreference() async throws {
        let s = service()
        s.settingsData = Data(#"{"schema":1,"settings":{"general":{"filterEnabled":true}}}"#.utf8)
        let written = await invoke(["write-preference", "settings.general.filterFailMode", "denyOnOverload"], service: s)
        #expect(written.status == 0, "\(written.err)")
        #expect(ServiceSettings(json: s.settingsData).filterFailMode == .denyOnOverload)
        let read = await invoke(["read-preference", "settings.general.filterFailMode"], service: s)
        #expect(read.out == "denyOnOverload\n")
        let removed = await invoke(["write-preference", "-r", "settings.general.filterFailMode"], service: s)
        #expect(removed.status == 0, "\(removed.err)")
        #expect(ServiceSettings(json: s.settingsData).filterFailMode == .allow, "without the key the mode is allow")
    }

    /// The encrypted-DNS setting is a JSON document kept in a string: an object there would make the app's settings unreadable.
    @Test("the DNS proxy setting is stored as text although it reads as JSON")
    func theDNSProxySettingIsStoredAsText() async throws {
        let s = service()
        s.settingsData = Data(#"{"schema":1,"settings":{}}"#.utf8)
        let proxy = #"{"enabled":true}"#
        let written = await invoke(["write-preference", "settings.dnsProxy", proxy], service: s)
        #expect(written.status == 0, "\(written.err)")
        #expect(try JSONValue.parse(s.settingsData).lookup("settings.dnsProxy") == .string(proxy))
    }

    @Test("write preference surfaces revision conflict")
    func writePreferenceSurfacesRevisionConflict() async {
        let s = service()
        s.settingsRevision = 0
        let v35 = await invoke(["write-preference", "a", "1"], service: s)
        let task = v35
        #expect(task.status == 0)
        // A stale revision from another writer is reported with the current number.
        let r = ServiceReplyError.revisionConflict(current: 9)
        #expect(Format.describe(r) == "the configuration changed meanwhile (now revision 9); run the command again")
    }

    /// Any program can start the tool, so the service never takes it for the app (`SignedAppOriginClassifier`), and the report says so.
    @Test("the tool never calls itself a direct client", arguments: [(ClientOrigin.direct, ClientOrigin.terminal), (.guiScripting, .guiScripting)])
    func theToolIsNeverADirectClient(ancestry: ClientOrigin, expected: ClientOrigin) {
        struct Ancestry: ClientOriginClassifying {
            let origin: ClientOrigin
            func origin(ofProcess pid: Int32) -> ClientOrigin { origin }
        }
        #expect(ServiceConnector.ownOrigin(Ancestry(origin: ancestry)) == expected)
    }

    @Test("restrictions reports settings and origin")
    func restrictionsReportsSettingsAndOrigin() async throws {
        let s = service()
        s.settingsData = Data(#"{"settings":{"security":{"allowTerminalAccess":false,"allowGlobalRuleEditing":true}}}"#.utf8)
        let closed = await invoke(["restrictions"], service: s, origin: .terminal)
        #expect(
            closed.out.contains("Permitted to this client:      nothing") && closed.out.contains("Allow terminal access:         off")
                && closed.out.contains("Allow global rule editing:     on"), "\(closed.out)")
        #expect(closed.out.contains("members of the 'admin' group"), "the default writers come from the service's table")
        // The switch alone, as an earlier version saved it, permits nothing.
        s.settingsData = Data(#"{"allowCommandLineAccess":true}"#.utf8)
        #expect(await invoke(["restrictions"], service: s, origin: .terminal).out.contains("Permitted to this client:      nothing"))
        s.settingsData = Data(
            #"{"settings":{"security":{"allowTerminalAccess":true,"programAccess":["changeRules","readHistory"],"programAccessUntil":4000000000}}}"#.utf8)
        let open = await invoke(["restrictions"], service: s, origin: .terminal)
        #expect(open.out.contains("Permitted to this client:      read the history, change rules (until 2096"), "\(open.out)")
        #expect(open.out.contains("Not permitted to this client: change settings, reduce the protection."))
        let json = await invoke(["restrictions", "-j"], service: s, origin: .terminal)
        let report = try JSONDecoder().decode(SettingsCommands.Report.self, from: Data(json.out.utf8))
        #expect(report.userID == 501)
        #expect(report.permissions == ["readHistory", "changeRules"])
        #expect(report.permissionsUntil == 4_000_000_000)
        #expect(report.clientOrigin == "terminal")
        #expect(await invoke(["restrictions"], service: s, origin: .guiScripting).out.contains("Permitted to this client:      nothing"))
        #expect(s.calls == [], "restrictions never writes")
    }

    /// The service says whether the caller is a configuration writer; the command reports it rather than guessing.
    @Test("restrictions reports the services writer standing")
    func restrictionsReportsTheServicesWriterStanding() async throws {
        let s = service()
        let older = await invoke(["restrictions"], service: s).out
        #expect(older.contains("Configuration writer:          not reported by the service"), "\(older)")
        s.callerIsWriter = false
        let user = await invoke(["restrictions"], service: s).out
        #expect(user.contains("Configuration writer:          no") && user.contains("Rights of this user:           own rules only"), "\(user)")
        #expect(user.contains("does not count this user as one"), "\(user)")
        s.callerIsWriter = true
        let writer = await invoke(["restrictions"], service: s).out
        #expect(writer.contains("Configuration writer:          yes") && writer.contains("Rights of this user:           all\n"), "\(writer)")
        let json = await invoke(["restrictions", "-j"], service: s)
        #expect(try JSONDecoder().decode(SettingsCommands.Report.self, from: Data(json.out.utf8)).isWriter == true)
    }
}
