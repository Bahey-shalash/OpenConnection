import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// What a program that may change rules, and no more, still cannot do with them: open the firewall as a whole. Pins invariants.md X26.
struct ProtectionStateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let curl = IdentityPattern(path: "/usr/bin/curl")

    private func wide(_ id: String = "wide", _ change: (inout Rule) -> Void = { _ in }) -> Rule {
        var rule = Rule(id: id, action: .allow)
        change(&rule)
        return rule
    }
    /// The owner's configuration: a group that is off and a profile that asks, both with a wide rule of the owner's own, and two more profiles.
    private var owner: Configuration {
        var waiting = wide("in-group")
        waiting.groupID = "off"
        var elsewhere = wide("in-profile")
        elsewhere.profileID = "home"
        var off = RuleGroup(id: "off")
        off.enabled = false
        return Configuration(
            policy: Policy(rules: [waiting, elsewhere], groups: [off]),
            profiles: [
                Profile(id: "home", name: "Home"), Profile(id: "open", name: "Open", mode: .silentAllow), Profile(id: "shut", name: "Shut", mode: .silentDeny)
            ])
    }
    private func opens(_ operations: [ConfigurationOperation], active: String? = nil) throws -> Bool {
        let edit = try ConfigurationEdits.applying(operations, to: owner, active: active)
        let before = try ProtectionState(owner, activeProfileID: active, settings: ServiceSettings(), at: now)
        return try ProtectionState(edit.configuration, activeProfileID: edit.active, settings: ServiceSettings(), at: now).opensMore(than: before)
    }

    @Test("a rule for every program and more than one server opens the firewall")
    func aRuleForEveryProgramAndMoreThanOneServer() throws {
        #expect(try opens([.upsertRule(wide())]))
        #expect(try opens([.upsertRule(wide { $0.destination = Destination(.any) })]))
        #expect(try opens([.upsertRule(wide { $0.destination = Destination(.cidr, "0.0.0.0/1") })]))
        #expect(try opens([.upsertRule(wide { $0.destination = Destination(.domain, "com") })]), "a whole top-level domain")
        #expect(try opens([.upsertRule(wide { $0.process = IdentityPattern(requireTrustedSignature: true) })]), "every signed program")
        #expect(try opens([.upsertRule(wide { $0.profileID = "shut" })]), "it waits in a profile the owner may go to")
    }

    @Test("a rule for one program or one server does not, and neither does one that is off or denies")
    func anOrdinaryRuleDoesNot() throws {
        #expect(try !opens([.upsertRule(wide { $0.process = curl })]))
        #expect(try !opens([.upsertRule(wide { $0.destination = Destination(.domain, "example.com") })]))
        #expect(try !opens([.upsertRule(wide { $0.destination = Destination(.ip, "192.0.2.1") })]))
        #expect(try !opens([.upsertRule(wide { $0.enabled = false })]), "the owner has to switch it on")
        #expect(try !opens([.upsertRule(wide { $0.action = .deny })]))
        #expect(try !opens([.deleteRule(id: "in-profile")]))
        #expect(try !opens([.upsertRule(wide { $0.presentation = .notify })]), "it says something about a connection and allows none")
    }

    @Test("a mode or a profile that asks less opens it, one that asks more does not")
    func aMoreOpenMode() throws {
        #expect(try opens([.setActiveProfile("open")]))
        #expect(try !opens([.setActiveProfile("shut")]))
        #expect(try opens([.setActiveProfile(nil)], active: "shut"), "Block mode is left")
        #expect(try !opens([.setActiveProfile("shut")], active: "open"))
    }

    @Test("the owner's own wide rules count when a program puts them in force")
    func theOwnersOwnWideRules() throws {
        #expect(try opens([.upsertGroup(RuleGroup(id: "off"))]), "the group is switched on")
        #expect(try opens([.setActiveProfile("home")]))
        #expect(try !opens([.upsertRule(wide("more") { $0.process = curl })], active: "home"), "what is in force already is no news")
    }
}

extension ConfigurationServiceTests {
    /// Pins invariants.md X26: the permission to change rules does not reach as far as opening the firewall, by any call.
    @Test("changing rules does not include opening the firewall")
    func changingRulesDoesNotIncludeOpeningTheFirewall() async throws {
        let configuration = Configuration(policy: Policy(rules: []), profiles: [Profile(id: "open", name: "Open", mode: .silentAllow)])
        let f = try await fixture(configuration)
        let program = administrator(.terminal)
        try await turnOn(f, #""allowTerminalAccess":true,"programAccess":["changeRules"],"programAccessUntil":4000000000"#)
        func revision() async -> UInt64 { await f.service.revisions().revision }
        func add(_ rule: Rule) async throws {
            _ = try await f.service.apply(ConfigurationChange(expectedRevision: await revision(), operations: [.upsertRule(rule)]), as: program)
        }
        try await add(Rule(id: "one", action: .allow, destination: Destination(.host, "a.example.com")))
        #expect(await error { try await add(Rule(id: "all", action: .allow)) } == .unauthorized)
        #expect(await error { _ = try await f.service.setActiveProfile("open", as: program) } == .unauthorized)
        #expect(await error { try await f.service.authorizeSubscription(.ruleGroup, as: program) } == .unauthorized)
        try await f.service.authorizeSubscription(.blocklist, as: program)
        #expect(await f.service.currentConfiguration().configuration.policy.rules.map(\.id) == ["one"])
        try await turnOn(
            f, #""allowTerminalAccess":true,"programAccess":["changeRules","reduceProtection"],"programAccessUntil":4000000000"#)
        try await add(Rule(id: "all", action: .allow))
        try await f.service.authorizeSubscription(.ruleGroup, as: program)
        #expect(try await f.service.setActiveProfile("open", as: program).profileID == "open")
    }
}
