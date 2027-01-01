import Foundation
import Testing
@testable import PolicyCore

/// What applying a policy file changes, when it would let something through, and the way back.
struct PolicyFilePlanTests {
    private func file(_ lists: [String], profiles: [String: [String]] = [:], exceptions: [PolicyFile.Exception] = []) -> PolicyFile {
        PolicyFile(mode: .enforce, profiles: profiles, lists: lists.map { .init(id: $0, path: $0 + ".txt", format: .domains) }, exceptions: exceptions)
    }
    private func plan(_ file: PolicyFile, _ names: [String: [String]], _ current: Configuration) throws -> PolicyFilePlan {
        try PolicyFilePlan(file, lists: file.lists.map { try PolicyFileList($0, data: PolicyFileList.text(names[$0.id] ?? [])) }, current: current)
    }
    private func exception(_ id: String, _ domain: String, _ lists: [String], profiles: [String]? = nil) -> PolicyFile.Exception {
        PolicyFile.Exception(id: id, domain: domain, includesSubdomains: false, lists: lists, profiles: profiles, expiresAt: nil)
    }
    private var base: Configuration {
        var online = Rule(id: "o", action: .deny, destination: Destination(.domain, "shared.example"))
        online.groupID = "online"
        return Configuration(
            policy: Policy(
                rules: [online, Rule(id: "mine", action: .allow)], groups: [RuleGroup(id: "online", isBlocklist: true, name: "Online")], mode: .silentAllow),
            profiles: [Profile(id: "3F2A", name: "My Work"), Profile(id: "home", name: "Home")])
    }

    @Test("a first apply adds lists and leaves everything else alone")
    func aFirstApplyAddsLists() throws {
        let file = file(
            ["ads", "more"], profiles: ["my-work": ["ads"], "travel": []], exceptions: [exception("ok", "ok.ads.example", ["ads"], profiles: ["my-work"])])
        let plan = try plan(file, ["ads": ["ads.example", "x.shared.example"], "more": ["ads.example"]], base)
        #expect(plan.newProfiles.map(\.id) == ["travel"])
        #expect(plan.newProfiles.first?.mode == .silentAllow)
        #expect(plan.newlyBlocked == ["ads.example"], "x.shared.example was blocked by the online list already")
        #expect(plan.sharedNames == 1)
        #expect(!plan.weakens && !plan.isEmpty)
        let result = plan.applied(to: base)
        try result.validate()
        #expect(result.policy.rules.prefix(2).map(\.id) == ["o", "mine"])
        let ads = try #require(result.policy.groups?.first { $0.id == "policy-file:ads" })
        #expect(ads.disabledInProfiles == ["travel"])
        #expect(ads.exceptions?.first?.profiles == ["3F2A"])
        #expect(result.policy.groups?.last?.disabledInProfiles == ["3F2A", "travel"])
        #expect(try self.plan(file, ["ads": ["ads.example", "x.shared.example"], "more": ["ads.example"]], result).isEmpty, "applying it again changes nothing")
    }

    @Test("a name counts as unblocked only when no blocklist blocks it any more")
    func aNameCountsAsUnblockedOnlyWhenNothingBlocksIt() throws {
        let before = try plan(file(["ads"]), ["ads": ["a.example", "b.example", "c.d.example", "shared.example"]], base).applied(to: base)
        let after = try plan(file(["ads"]), ["ads": ["a.example", "d.example"]], before)
        #expect(after.lists[0].removed == ["b.example", "c.d.example", "shared.example"])
        #expect(after.newlyUnblocked == ["b.example"])
        #expect(after.weakens)
        #expect(try plan(file(["ads"]), ["ads": ["a.example", "b.example", "c.d.example", "shared.example", "new.example"]], before).weakens == false)
    }

    @Test("a removed list, a profile that loses one and a new exception all count as letting something through")
    func everyWayToLetSomethingThroughCounts() throws {
        let names = ["ads": ["a.example"], "more": ["m.example"]]
        let start = try plan(file(["ads", "more"], profiles: ["home": ["ads", "more"]]), names, base).applied(to: base)
        let removed = try plan(file(["ads"], profiles: ["home": ["ads"]]), names, start)
        #expect(removed.removedLists.map(\.id) == ["policy-file:more"])
        #expect(removed.weakens && removed.newlyUnblocked == ["m.example"])
        #expect(removed.applied(to: start).policy.rules.contains { $0.groupID == "policy-file:more" } == false)
        let profile = try plan(file(["ads", "more"], profiles: ["home": ["ads"]]), names, start)
        #expect(profile.weakens && profile.lists[1].profilesLost == ["home"] && profile.newlyUnblocked.isEmpty)
        let excepted = try plan(file(["ads", "more"], profiles: ["home": ["ads", "more"]], exceptions: [exception("e", "x.a.example", ["ads"])]), names, start)
        #expect(excepted.weakens && excepted.lists[0].exceptionsAdded.map(\.id) == ["e"])
    }

    @Test("what the user switched off stays off")
    func whatTheUserSwitchedOffStaysOff() throws {
        var current = try plan(file(["ads"], profiles: ["home": ["ads"]]), ["ads": ["a.example", "b.example"]], base).applied(to: base)
        let index = try #require(current.policy.groups?.firstIndex { $0.id == "policy-file:ads" })
        current.policy.groups?[index].enabled = false
        current.policy.groups?[index].disabledInProfiles = ["3F2A"]
        for rule in current.policy.rules.indices where current.policy.rules[rule].destination?.value == "b.example" {
            current.policy.rules[rule].enabled = false
        }
        let next = try plan(file(["ads"], profiles: ["home": ["ads"]]), ["ads": ["a.example", "b.example", "c.example"]], current)
        #expect(next.newlyBlocked.isEmpty, "the list is switched off")
        let result = next.applied(to: current)
        #expect(result.policy.groups?.last?.enabled == false)
        #expect(result.policy.groups?.last?.disabledInProfiles == ["3F2A"], "the file does not name that profile")
        #expect(result.policy.rules.first { $0.destination?.value == "b.example" }?.enabled == false)
    }

    @Test("the approval code changes with the files and with the lists in force, and only then")
    func theApprovalCodeStandsForOneChange() throws {
        let names = ["ads": ["a.example"]]
        let code = try plan(file(["ads"]), names, base).approvalCode()
        #expect(try plan(file(["ads"]), names, base).approvalCode() == code)
        #expect(try plan(file(["ads"]), ["ads": ["a.example", "b.example"]], base).approvalCode() != code)
        #expect(try plan(file(["ads"], exceptions: [exception("e", "a.example", ["ads"])]), names, base).approvalCode() != code)
        var other = base
        other.policy.groups?[0].enabled = false
        #expect(
            try plan(file(["ads"]), ["ads": ["shared.example"]], other).approvalCode() != plan(file(["ads"]), ["ads": ["shared.example"]], base).approvalCode())
    }

    @Test("lists in force are written as a policy file that changes nothing when it is applied")
    func anExportIsTheWayBack() throws {
        let file = file(
            ["ads", "more"], profiles: ["my-work": ["ads"], "home": ["ads", "more"]],
            exceptions: [exception("ok", "ok.a.example", ["ads", "more"], profiles: ["home"])])
        let current = try plan(file, ["ads": ["a.example"], "more": ["m.example"]], base).applied(to: base)
        let managed = (current.policy.groups ?? []).filter(PolicyFilePlan.isManaged).map(\.id)
        let export = try PolicyFile.exporting(managed, of: current)
        #expect(export.losses.isEmpty)
        #expect(export.file.profiles == ["my-work": ["ads"], "home": ["ads", "more"]])
        #expect(export.file.exceptions == file.exceptions)
        let reread = try PolicyFile(parsing: export.file.serialized())
        #expect(try plan(reread, ["ads": export.names["ads.txt"] ?? [], "more": export.names["more.txt"] ?? []], current).isEmpty)
        let online = try PolicyFile.exporting(["online"], of: current)
        #expect(online.file.lists.map(\.id) == ["online"])
        #expect(online.names["online.txt"] == ["shared.example"])
    }

    /// Such names come from an imported rule file or a backup. The export wrote them, and the file it made was refused.
    @Test("an export leaves out the names and exceptions a policy file cannot hold, says so, and can be read")
    func anExportCanAlwaysBeRead() throws {
        var current = base
        for (id, name) in [("under", "_ads.example.com"), ("label", "local")] {
            var rule = Rule(id: id, action: .deny, destination: Destination(.domain, name))
            rule.groupID = "online"
            current.policy.rules.append(rule)
        }
        current.policy.groups?[0].exceptions = [ListException(id: "one", name: "local"), ListException(id: "two", name: "x.shared.example")]
        let export = try PolicyFile.exporting(["online"], of: current)
        #expect(export.names["online.txt"] == ["shared.example"])
        #expect(export.losses == ["Online: 2 names that a list file cannot hold", "Online: the exception for local"])
        let reread = try PolicyFile(parsing: export.file.serialized())
        #expect(reread.exceptions.map(\.domain) == ["x.shared.example"])
        let list = try PolicyFileList(reread.lists[0], data: PolicyFileList.text(export.names["online.txt"] ?? []))
        #expect(list.rejectedLines.isEmpty)
        current.policy.rules.removeAll { $0.id == "o" }
        let nothing = try PolicyFile.exporting(["online"], of: current)
        #expect(nothing.file.lists.isEmpty && nothing.losses == ["Online: left out, because it has no names that a list file can hold"])
    }

    @Test("an export leaves out a public suffix, which a list file refuses, and keeps the names below it")
    func anExportLeavesOutAPublicSuffix() throws {
        var current = base
        for name in ["co.uk", "ads.co.uk"] {
            var rule = Rule(id: name, action: .deny, destination: Destination(.domain, name))
            rule.groupID = "online"
            current.policy.rules.append(rule)
        }
        let export = try PolicyFile.exporting(["online"], of: current) { $0 == "co.uk" }
        #expect(export.names["online.txt"] == ["ads.co.uk", "shared.example"])
        #expect(export.losses == ["Online: 1 name that a list file cannot hold"])
        let text = PolicyFileList.text(export.names["online.txt"] ?? [])
        #expect(try PolicyFileList(export.file.lists[0], data: text) { $0 == "co.uk" }.rejectedLines.isEmpty)
        #expect(try PolicyFile.exporting(["online"], of: current).losses.isEmpty, "without the list of suffixes nothing is left out")
    }

    @Test("profiles that cannot be told apart are refused")
    func ambiguousProfilesAreRefused() throws {
        var current = base
        current.profiles.append(Profile(id: "9", name: "my work"))
        #expect(throws: PolicyFileError.self) { try plan(file(["ads"], profiles: ["my-work": []]), ["ads": ["a.example"]], current) }
        #expect(throws: PolicyFileError.self) { try PolicyFile.exporting(["online"], of: current) }
    }
}
