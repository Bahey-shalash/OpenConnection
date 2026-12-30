import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// The indirect ways to open the firewall for a program that may change settings, or rules, and was not permitted to reduce the protection.
/// Pins invariants.md X26.
extension ConfigurationServiceTests {
    private func object(_ access: String, _ rest: String = "") -> String {
        #"{"schema":1,"settings":{"security":{"allowTerminalAccess":true,"programAccess":[\#(access)],"programAccessUntil":4000000000}\#(rest)}}"#
    }
    /// Saves settings the owner chose, then tries `rest` as a program with `access`.
    private func tries(_ rest: String, after owner: String = "", with access: String, on f: Fixture) async throws -> ServiceError? {
        func save(_ json: String, as actor: ConfigurationActor) async throws {
            let revision = await f.service.settings().revision
            _ = try await f.service.updateSettings(SettingsChange(expectedRevision: revision, data: Data(json.utf8)), as: actor)
        }
        try await save(object(access, owner), as: administrator())
        return await error { try await save(object(access, rest), as: administrator(.terminal)) }
    }

    @Test(
        "changing settings does not include letting more through by a side door",
        arguments: [
            (#""allowApplePrograms":false"#, #""allowApplePrograms":true"#), (#""allowApplePrograms":false"#, ""), (#""10.0.0.0/8""#, #""0.0.0.0/1""#),
            (#"\"mine\""#, #"\"other\""#), (#""enabled":true"#, #""enabled":false"#), (#""host":"dns.example""#, #""host":"other.example""#)
        ])
    func settingsThatLetMoreThrough(now: String, then: String) async throws {
        let f = try await fixture()
        let owner =
            #","general":{"allowApplePrograms":false},"monitor":{"additionalLocalRanges":["10.0.0.0/8"]},"dnsProxy":"{\"resolver\":\"mine\"}""#
            + #","dns":{"enabled":true,"primary":{"host":"dns.example"},"testDomain":"a.example"}"#
        let change = owner.replacingOccurrences(of: now, with: then)
        try #require(change != owner)
        #expect(try await tries(change, after: owner, with: #""changeSettings""#, on: f) == .unauthorized)
        #expect(try await tries(change, after: owner, with: #""changeSettings","reduceProtection""#, on: f) == nil)
        #expect(try await tries(owner, after: owner, with: #""changeSettings""#, on: f) == nil, "nothing changed")
        let harmless = owner.replacingOccurrences(of: "a.example", with: "b.example")
        #expect(try await tries(harmless, after: owner, with: #""changeSettings""#, on: f) == nil, "the name the test page looks up")
    }

    @Test("no permission lets a program have the app answer its questions with Allow")
    func noProgramMakesQuestionsAnswerThemselves() async throws {
        let f = try await fixture()
        let all = #""changeRules","changeSettings","reduceProtection""#
        let allow = #","alert":{"timeoutEnabled":true,"timeoutAction":"allow","timeoutSeconds":20}"#
        #expect(try await tries(allow, with: all, on: f) == .unauthorized)
        #expect(try await tries(allow, after: #","alert":{"timeoutEnabled":true,"timeoutAction":"deny"}"#, with: all, on: f) == .unauthorized)
        let wider = #","alert":{"timeoutEnabled":true,"timeoutAction":"allow","timeoutSeconds":20,"defaultScope":"anyServer"}"#
        #expect(try await tries(wider, after: allow, with: all, on: f) == .unauthorized, "the owner's own automatic Allow does not get wider")
        #expect(try await tries(allow + #","general":{"showMenuBarExtra":false}"#, after: allow, with: all, on: f) == nil, "it stays as it is")
        #expect(try await tries("", after: allow, with: all, on: f) == nil, "a program may switch it off")
        #expect(try await tries(#","alert":{"timeoutEnabled":true,"timeoutAction":"deny"}"#, with: all, on: f) == nil)
    }

    @Test("no permission lets a program allow programs to press Allow")
    func noProgramLetsProgramsPressAllow() async throws {
        let f = try await fixture()
        func save(_ on: Bool, as actor: ConfigurationActor) async throws {
            let json = object(#""changeRules","changeSettings","reduceProtection""#).replacingOccurrences(
                of: #""allowTerminalAccess":true"#, with: #""allowTerminalAccess":true,"allowProgramAnswers":\#(on)"#)
            let revision = await f.service.settings().revision
            _ = try await f.service.updateSettings(SettingsChange(expectedRevision: revision, data: Data(json.utf8)), as: actor)
        }
        try await save(false, as: administrator())
        #expect(await error { try await save(true, as: administrator(.terminal)) } == .unauthorized)
        try await save(true, as: administrator())
        #expect(await error { try await save(true, as: administrator(.terminal)) } == nil, "it stays as the owner left it")
        #expect(await error { try await save(false, as: administrator(.terminal)) } == nil, "a program may switch it off")
    }

    @Test("no permission lets a program put a rule under Suggestions")
    func noProgramSuggestsARuleThroughTheSettings() async throws {
        let f = try await fixture()
        let all = #""changeRules","changeSettings","reduceProtection""#
        func saves(_ rules: String, _ general: String = "{}", as actor: ConfigurationActor) async -> ServiceError? {
            let json = String(object(all, #","general":\#(general)"#).dropLast()) + rules + "}"
            return await error {
                let revision = await f.service.settings().revision
                _ = try await f.service.updateSettings(SettingsChange(expectedRevision: revision, data: Data(json.utf8)), as: actor)
            }
        }
        let owners = #","expiredRules":[{"id":"a"}]"#
        #expect(await saves(owners, as: administrator()) == nil)
        #expect(await saves(#","expiredRules":[{"id":"a"},{"id":"planted"}]"#, as: administrator(.terminal)) == .unauthorized)
        #expect(await saves(owners, #"{"showMenuBarExtra":false}"#, as: administrator(.terminal)) == nil, "they stay as they are")
        #expect(await saves("", as: administrator(.terminal)) == nil, "a program may drop them")
        #expect(await saves(owners, as: administrator(.terminal)) == .unauthorized)
    }

    @Test("a program cannot have the network leave Block mode by linking networks anew, although the looser profile was within reach before")
    func linkingNetworksAnewToLeaveBlockMode() async throws {
        let (home, cafe) = (NetworkMatch(wifiSSID: "Home"), NetworkMatch(wifiSSID: "Café"))
        let ask = Profile(id: "ask", name: "Ask", networks: [home])
        let shut = Profile(id: "shut", name: "Shut", mode: .silentDeny, networks: [cafe])
        let f = try await fixture(Configuration(policy: Policy(rules: []), profiles: [ask, shut]))
        try await turnOnSwitching(f)
        _ = try await f.service.setActiveProfile("shut", as: administrator())
        func edits(_ operation: ConfigurationOperation) async -> ServiceError? {
            await error {
                let change = ConfigurationChange(expectedRevision: await f.service.revisions().revision, operations: [operation])
                _ = try await f.service.apply(change, as: administrator(.terminal))
            }
        }
        #expect(await edits(.upsertProfile(Profile(id: "ask", name: "Ask", networks: [home, cafe]))) == .unauthorized)
        #expect(await edits(.upsertProfile(Profile(id: "ask", name: "Ask", priority: 9, networks: [home]))) == .unauthorized)
        #expect(await edits(.upsertProfile(Profile(id: "shut", name: "Shut", mode: .silentDeny))) == .unauthorized, "nothing brings Block mode any more")
        #expect(await edits(.upsertProfile(Profile(id: "ask", name: "Another Name", networks: [home]))) == nil, "a name decides nothing")
        #expect(await edits(.deleteProfile(id: "ask")) == nil, "only Block mode is left to come")
    }

    @Test("a program cannot have the network switch to a profile that lets more through")
    func automaticSwitchingToAnOpenProfile() async throws {
        let home = NetworkMatch(wifiSSID: "Home")
        let configuration = Configuration(
            policy: Policy(rules: []),
            profiles: [
                Profile(id: "open", name: "Open", mode: .silentAllow), Profile(id: "ask", name: "Ask"), Profile(id: "shut", name: "Shut", mode: .silentDeny)
            ])
        let f = try await fixture(configuration)
        let settings = #""changeSettings""#
        func activating(_ id: String) -> String {
            #","profiles":{"automaticSwitching":true,"unknownNetwork":"activate","unknownNetworkProfileID":"\#(id)"}"#
        }
        #expect(try await tries(activating("open"), with: settings, on: f) == .unauthorized)
        #expect(try await tries(activating("ask"), with: settings, on: f) == nil)
        #expect(try await tries(activating("shut"), with: settings, on: f) == nil)
        #expect(try await tries(activating("open"), with: #""changeSettings","reduceProtection""#, on: f) == nil)
        // The same from the other side: Block mode, and a profile that asks gets a network while switching is on.
        _ = try await tries("", after: #","profiles":{"automaticSwitching":true}"#, with: settings, on: f)
        _ = try await f.service.setActiveProfile("shut", as: administrator())
        try await turnOnSwitching(f)
        let revision = await f.service.revisions().revision
        let change = ConfigurationChange(expectedRevision: revision, operations: [.upsertProfile(Profile(id: "ask", name: "Ask", networks: [home]))])
        #expect(await error { _ = try await f.service.apply(change, as: administrator(.terminal)) } == .unauthorized)
        _ = try await f.service.apply(change, as: administrator())
    }
    private func turnOnSwitching(_ f: Fixture) async throws {
        let revision = await f.service.settings().revision
        let json = object(#""changeSettings""#, #","profiles":{"automaticSwitching":true,"unknownNetwork":"nothing"}"#)
        _ = try await f.service.updateSettings(SettingsChange(expectedRevision: revision, data: Data(json.utf8)), as: administrator())
    }

    @Test(
        "a range of addresses and a name anyone can register under are more than one server",
        arguments: [["0.0.0.0-255.255.255.255"], ["192.0.2.1", "0.0.0.0/0"]])
    func aRangeWrittenAsAnAddress(values: [String]) async throws {
        let f = try await fixture(Configuration(policy: Policy(rules: [])))
        try await turnOn(f, #""allowTerminalAccess":true,"programAccess":["changeRules"],"programAccessUntil":4000000000"#)
        func adds(_ destination: Destination) async -> ServiceError? {
            await error {
                let rule = Rule(id: UUID().uuidString, action: .allow, destination: destination)
                let change = ConfigurationChange(expectedRevision: await f.service.revisions().revision, operations: [.upsertRule(rule)])
                _ = try await f.service.apply(change, as: administrator(.terminal))
            }
        }
        var range = Destination(.ip)
        range.values = values
        #expect(await adds(range) == .unauthorized)
        for name in ["co.uk", "CO.UK", "Co.Uk.", "公司.cn"] { #expect(await adds(Destination(.domain, name)) == .unauthorized, "\(name)") }
        #expect(await adds(Destination(.domain, "example.co.uk")) == nil)
        range.values = ["192.0.2.1", "192.0.2.7"]
        #expect(await adds(range) == nil)
    }
}
