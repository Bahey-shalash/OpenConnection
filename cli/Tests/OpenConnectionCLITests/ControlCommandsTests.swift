import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// `rule`, `mode`, `pause` and `resume` against the fake service.
struct ControlCommandsTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }
    private func rule(_ s: FakeService, _ id: String) -> Rule? { s.configuration.policy.rules.first { $0.id == id } }

    @Test("a rule is added, switched off and removed")
    func ruleLifecycle() async throws {
        let s = service()
        let added = await invoke(["rule", "add", "deny", "Ads.Example.net", "--subdomains", "--port", "443", "--tcp", "--for", "1h"], service: s)
        #expect(added.status == 0, "\(added.err)")
        let new = try #require(s.configuration.policy.rules.first { $0.destination?.value == "ads.example.net" })
        #expect(new.action == .deny && new.destination?.kind == .domain && new.userID == 501 && new.transport == .tcp)
        #expect(new.ports == [PortRange(443)])
        #expect(new.lifetime?.deadline == Date(timeIntervalSince1970: 1_800_003_600))
        #expect(await invoke(["rule", "list"], service: s).out.contains("ads.example.net and below"))
        #expect(await invoke(["rule", "disable", new.id], service: s).status == 0)
        #expect(rule(s, new.id)?.enabled == false)
        #expect(await invoke(["rule", "enable", new.id], service: s).status == 0)
        #expect(await invoke(["rule", "remove", new.id], service: s).status == 0)
        #expect(rule(s, new.id) == nil)
    }

    @Test("addresses, ranges and rules for every user")
    func addressRules() async {
        let s = service()
        #expect(await invoke(["rule", "add", "allow", "10.0.0.0/8", "--all-users"], service: s).status == 0)
        let range = s.configuration.policy.rules.first { $0.destination?.kind == .cidr }
        #expect(range != nil && range?.userID == nil)
    }

    /// A rule of the notify, sound or hide matcher carries the action allow and allows nothing.
    @Test("a rule that only presents connections is not listed or explained as allowing")
    func aPresentationRuleIsNotCalledAllow() async throws {
        let s = service()
        var rules: [Rule] = []
        for (id, kind) in [("p1", PresentationKind.notify), ("p2", .playSound), ("p3", .hideFromMonitor)] {
            var rule = Rule(id: id, action: .allow, destination: Destination(.host, "\(id).example.net"))
            rule.presentation = kind
            rules.append(rule)
        }
        s.configuration.policy.rules.append(contentsOf: rules)
        let list = await invoke(["rule", "list"], service: s).out.split(separator: "\n")
        for (id, word) in [("p1", "notify"), ("p2", "sound"), ("p3", "hide")] {
            let row = try #require(list.first { $0.hasPrefix(id) })
            #expect(row.contains(word) && !row.contains("allow"), "\(row)")
        }
        s.explanation = ExplainReply(
            revision: 7, activeProfileID: nil, mode: .interactive, lookup: nil,
            connection: ExplainedVerdict(action: .ask, reason: "Interactive mode"), connectionOtherwise: nil,
            matching: [ExplainedRule(ruleID: "p1", action: .allow, destination: "p1.example.net")], exceptions: [], addressRulesChecked: true)
        let explained = await invoke(["explain", "p1.example.net"], service: s)
        #expect(explained.out.contains("Also matches: rule p1 for p1.example.net (notify)."), "\(explained.out + explained.err)")
    }

    @Test("a mistake changes nothing")
    func mistakes() async {
        let s = service()
        let before = s.revision
        for arguments in [
            ["rule", "add", "deny", "any"], ["rule", "add", "maybe", "a.example"], ["rule", "add", "deny", "not a name"], ["rule", "bogus"],
            ["rule", "remove"], ["rule", "list", "--port", "1"], ["mode", "off"], ["pause", "1h", "--until-resumed"], ["pause", "soon"]
        ] { #expect(await invoke(arguments, service: s).status == 2, "\(arguments)") }
        #expect(await invoke(["rule", "remove", "r1", "nosuch"], service: s).status == 1)
        #expect(s.revision == before && rule(s, "r1") != nil)
    }

    @Test("the mode is shown, set, and set in the active profile")
    func mode() async {
        let s = service()
        #expect(await invoke(["mode"], service: s).out == "ask\n")
        #expect(await invoke(["mode", "deny"], service: s).status == 0)
        #expect(s.operationMode == .silentDeny)
        s.activeProfileID = "home"
        let inProfile = await invoke(["mode", "allow"], service: s)
        #expect(inProfile.out.contains("in profile Home"), "\(inProfile.out)")
        #expect(s.configuration.profiles.first { $0.id == "home" }?.mode == .silentAllow)
    }

    @Test("pausing and resuming write what the app's switch writes")
    func pauseAndResume() async {
        let s = service()
        s.settingsData = Data(#"{"settings":{"general":{"blockAllTraffic":true}}}"#.utf8)
        let paused = await invoke(["pause", "1h"], service: s)
        #expect(paused.status == 0, "\(paused.err)")
        var settings = ServiceSettings(json: s.settingsData)
        #expect(!settings.filterEnabled && !settings.blockAllTraffic)
        #expect(settings.filterResumesAt == Date(timeIntervalSince1970: 1_800_003_600))
        #expect(await invoke(["resume"], service: s).status == 0)
        settings = ServiceSettings(json: s.settingsData)
        #expect(settings.filterEnabled && settings.filterResumesAt == nil)
        #expect(await invoke(["pause", "--until-resumed"], service: s).status == 0)
        #expect(ServiceSettings(json: s.settingsData).filterResumesAt == nil)
    }
}
