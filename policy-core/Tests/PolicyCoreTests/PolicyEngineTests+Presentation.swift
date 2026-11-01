import Foundation
import Testing
@testable import PolicyCore

/// Spec rows 1, 2, 20, 22 and 23: hide, notify and sound rules, BPF targets and unapproved rules.
extension PolicyEngineTests {
    @Test("hide rules are a separate matcher")
    func hideRulesAreASeparateMatcher() throws {
        var hide = Rule(id: "hide", action: .allow, destination: Destination(.domain, "example.com"))
        hide.presentation = .hideFromMonitor
        var e = try makeEngine([hide, hostRule("deny", .deny, "api.example.com")])
        var result = e.evaluate(rowFlow())
        #expect(result.action == .deny, "a hide rule never decides the verdict")
        #expect(result.ruleID == "deny")
        #expect(result.hideFromMonitor)
        #expect(result.hidingRuleIDs == ["hide"])
        result = e.evaluate(rowFlow(names: ["other.test"]))
        #expect(!result.hideFromMonitor)
        // A hide rule alone gives no filter match.
        e = try makeEngine([hide], mode: .silentDeny)
        result = e.evaluate(rowFlow())
        #expect(result.action == .deny)
        #expect(result.hideFromMonitor)
        #expect(result.selectionStatus == .operationMode)
        // Disabled rules, disabled groups and other profiles are excluded like filter rules.
        hide.enabled = false
        e = try makeEngine([hide])
        #expect(!(e.evaluate(rowFlow()).hideFromMonitor))
        hide.enabled = nil
        hide.profileID = "work"
        e = try makeEngine([hide])
        #expect(!(e.evaluate(rowFlow()).hideFromMonitor))
        var work = rowFlow()
        work.profileID = "work"
        #expect(e.evaluate(work).hideFromMonitor)
    }
    @Test("notify and sound rules fire for every match filtered by their condition")
    func notifyAndSoundRulesFireForEveryMatchFilteredByTheirCondition() throws {
        func presentation(_ id: String, _ kind: PresentationKind, _ condition: NotificationCondition?) -> Rule {
            var rule = Rule(id: id, action: .allow, destination: Destination(.domain, "example.com"))
            rule.presentation = kind
            rule.notificationCondition = condition
            return rule
        }
        let notifications = [
            presentation("n-always", .notify, nil), presentation("n-allow", .notify, .allowedOnly), presentation("n-deny", .notify, .deniedOnly),
            presentation("s-deny", .playSound, .deniedOnly), presentation("s-always", .playSound, .always)
        ]
        var e = try makeEngine(notifications + [hostRule("allow", .allow, "api.example.com")])
        var result = e.evaluate(rowFlow())
        #expect(result.action == .allow)
        #expect(result.notifyingRuleIDs == ["n-allow", "n-always"])
        #expect(result.soundRuleIDs == ["s-always"])
        e = try makeEngine(notifications + [hostRule("deny", .deny, "api.example.com")])
        result = e.evaluate(rowFlow())
        #expect(result.notifyingRuleIDs == ["n-always", "n-deny"])
        #expect(result.soundRuleIDs == ["s-always", "s-deny"])
        #expect(result.notify)
        #expect(result.playSound)
        // A pending alert is neither allowed nor denied: only unconditional rules fire.
        e = try makeEngine(notifications)
        result = e.evaluate(rowFlow())
        #expect(result.action == .ask)
        #expect(result.notifyingRuleIDs == ["n-always"])
        #expect(result.soundRuleIDs == ["s-always"])
        // Legacy flags are per-rule entries that fire whether or not their rule wins.
        var loser = hostRule("loser", .allow, "api.example.com")
        loser.notify = true
        var winner = hostRule("winner", .deny, "api.example.com")
        winner.priority = 1
        e = try makeEngine([loser, winner])
        result = e.evaluate(rowFlow())
        #expect(result.ruleID == "winner")
        #expect(result.notifyingRuleIDs == ["loser"])
    }
    @Test("presentation entries never reach blocklists")
    func presentationEntriesNeverReachBlocklists() throws {
        var rule = Rule(id: "bad", action: .deny, destination: Destination(.domain, "example.com"))
        rule.groupID = "list"
        rule.presentation = .notify
        #expect(throws: (any Error).self) { try makeEngine([rule], groups: [RuleGroup(id: "list", isBlocklist: true)]) }
    }

    // MARK: Rows 10 and 11

    @Test("BPF target rules are excluded from every matcher")
    func bpfTargetRulesAreExcludedFromEveryMatcher() throws {
        var bpf = hostRule("bpf", .deny, "api.example.com")
        bpf.bpfTarget = true
        var hide = hostRule("hide", .allow, "api.example.com")
        hide.presentation = .hideFromMonitor
        hide.bpfTarget = true
        var notify = hostRule("notify", .allow, "api.example.com")
        notify.presentation = .notify
        notify.bpfTarget = true
        var flagged = hostRule("flagged", .allow, "api.example.com")
        flagged.notify = true
        flagged.bpfTarget = true
        var e = try makeEngine([bpf, hide, notify, flagged], mode: .silentAllow)
        let result = e.evaluate(rowFlow())
        #expect(result.selectionStatus == .operationMode)
        #expect(result.matchingRuleIDs.isEmpty)
        #expect(!result.hideFromMonitor)
        #expect(!result.notify)
        // The .lsrules importer never creates one: bpf rules are skipped and reported.
        let imported = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote": "bpf", "action": "deny""#))
        #expect(imported.rules.isEmpty)
        #expect(imported.report.findings.contains { $0.kind == .unsupported })
    }
    @Test("unapproved rules and blocklist entries still match")
    func unapprovedRulesAndBlocklistEntriesStillMatch() throws {
        var normal = hostRule("normal", .deny, "api.example.com")
        normal.isApproved = false
        var entry = Rule(id: "entry", action: .deny, destination: Destination(.domain, "example.com"))
        entry.groupID = "bl"
        entry.isApproved = false
        var e = try makeEngine([normal])
        #expect(e.evaluate(rowFlow()).ruleID == "normal")
        e = try makeEngine([entry], groups: [RuleGroup(id: "bl", isBlocklist: true)])
        let result = e.evaluate(rowFlow())
        #expect(result.action == .deny)
        #expect(result.blocklistHit?.kind == .domain)
    }

    // MARK: Row 13 and 27
}
