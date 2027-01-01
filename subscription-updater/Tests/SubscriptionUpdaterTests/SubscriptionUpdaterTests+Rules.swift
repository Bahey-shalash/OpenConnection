import Foundation
import PolicyCore
import SharedTestSupport
import Testing

@testable import SubscriptionUpdater

/// How a downloaded list is merged into the policy: the import strategies and the `.lsrules` parsers.
extension SubscriptionUpdaterTests {
    @Test("applying a strategy preserves the disabled state")
    func strategyApplicationPreservesDisabledState() async throws {
        net.reset { _ in self.text("a.example.com\nb.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config(strategy: .replaceGroup))
        var r = try await u.update(id: "s1", policy: emptyPolicy())
        var policy = r.policy
        // User disables one entry (false-positive handling) and the whole group stays enabled/disabled as-is.
        let disabledID = try #require(policy.rules.first { $0.destination?.value == "a.example.com" }).id
        let idx = try #require(policy.rules.firstIndex { $0.id == disabledID })
        policy.rules[idx].enabled = false
        policy.groups![0].enabled = false
        // Also an unrelated group's rule must be untouched.
        policy.groups!.append(RuleGroup(id: "other"))
        var other = Rule(id: "o1", action: .allow, destination: Destination(.domain, "keep.example"))
        other.groupID = "other"
        policy.rules.append(other)
        clock.advance(by: 3601)
        net.reset { _ in self.text("a.example.com\nc.example.com\n", etag: "\"v2\"") }
        r = try await u.update(id: "s1", policy: policy)
        #expect(r.outcome == .updated(ruleCount: 2))
        let inGroup = r.policy.rules.filter { $0.groupID == "g1" }
        #expect(Set(inGroup.compactMap { $0.destination?.value }) == ["a.example.com", "c.example.com"])
        #expect(inGroup.first { $0.id == disabledID }?.enabled == false)
        #expect(inGroup.first { $0.destination?.value == "c.example.com" }?.enabled != false)
        #expect(r.policy.groups?.first { $0.id == "g1" }?.enabled == false)
        #expect(r.policy.rules.contains { $0.id == "o1" })
    }

    @Test("retain-existing keeps the existing rules and adds new ones")
    func retainExistingKeepsExistingRulesAndAddsNew() async throws {
        net.reset { _ in self.text("a.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config(strategy: .retainExisting))
        var r = try await u.update(id: "s1", policy: emptyPolicy())
        var policy = r.policy
        policy.rules[0].enabled = false
        clock.advance(by: 3601)
        net.reset { _ in self.text("a.example.com\nb.example.com\n", etag: "\"v2\"") }
        r = try await u.update(id: "s1", policy: policy)
        #expect(r.policy.rules.count == 2)
        #expect(r.policy.rules.filter { $0.enabled == false }.count == 1)
        // Removed upstream entries stay under retainExisting (documented behavior of that strategy).
        clock.advance(by: 3601)
        net.reset { _ in self.text("b.example.com\n", etag: "\"v3\"") }
        r = try await u.update(id: "s1", policy: r.policy)
        #expect(r.policy.rules.count == 2)
    }

    @Test("a rule the publisher switched off follows the publisher until the person switches it")
    func publisherSwitchedOffRuleFollowsThePublisherUntilThePersonSwitchesIt() async throws {
        func body(aOff: Bool, extra: String) -> String {
            let a = aOff ? #","disabled":true"# : ""
            return #"{"name":"x","rules":[{"action":"deny","process":"any","remote-domains":"a.example"\#(a)},"#
                + #"{"action":"deny","process":"any","remote-domains":"b.example","disabled":true},"#
                + #"{"action":"deny","process":"any","remote-domains":"\#(extra)"}]}"#
        }
        func on(_ name: String, in policy: Policy) throws -> Bool {
            try #require(policy.rules.first { $0.destination?.value == name }).enabled != false
        }
        net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(body(aOff: true, extra: "c.example").utf8)) }
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        try await updater.add(config(kind: .ruleGroup))
        var policy = try await updater.update(id: "s1", policy: Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true)])).policy
        #expect(try !on("a.example", in: policy) && !on("b.example", in: policy))

        let b = try #require(policy.rules.firstIndex { $0.destination?.value == "b.example" })
        policy.rules[b].enabled = true
        clock.advance(by: 3601)
        net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(body(aOff: false, extra: "d.example").utf8)) }
        policy = try await updater.update(id: "s1", policy: policy).policy
        #expect(try on("a.example", in: policy), "the publisher switched it on, and nobody else had touched it")
        #expect(try on("b.example", in: policy), "the person switched it on")
    }

    @Test("an allow rule that came switched off waits for the person, whatever the publisher does with the switch")
    func allowRuleThatCameSwitchedOffWaitsForThePerson() async throws {
        func serve(off: Bool) {
            let body = #"{"name":"x","rules":[{"action":"allow","process":"any","remote-domains":"ok.example"\#(off ? #","disabled":true"# : "")}]}"#
            net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8)) }
        }
        serve(off: true)
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        try await updater.add(config(kind: .ruleGroup))
        var policy = try await updater.update(id: "s1", policy: Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true)])).policy
        serve(off: false)
        policy = try await updater.update(id: "s1", policy: policy, force: true).policy
        #expect(policy.rules.first?.enabled == false)
        // Switched on by the person, it is not switched off again by the next update.
        policy.rules[0].enabled = true
        policy = try await updater.update(id: "s1", policy: policy, force: true).policy
        #expect(policy.rules.first?.enabled != false)
    }

    /// A rule group denying `r.example`; a new answer every time, never a 304.
    private func serveRule(off: Bool) {
        let disabled = off ? #","disabled":true"# : ""
        let body = #"{"name":"x","rules":[{"action":"deny","process":"any","remote-domains":"r.example"\#(disabled)}]}"#
        net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json", "ETag": "\"v1\""], body: Data(body.utf8)) }
    }

    private func isOn(_ policy: Policy) throws -> Bool { try #require(policy.rules.first).enabled != false }

    /// The person switched the rule off, and after that the publisher did too.
    private func switchedOffByBoth(_ updater: SubscriptionUpdater) async throws -> Policy {
        serveRule(off: false)
        try await updater.add(config(kind: .ruleGroup))
        var policy = try await updater.update(id: "s1", policy: Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true)])).policy
        policy.rules[0].enabled = false
        serveRule(off: true)
        return try await updater.update(id: "s1", policy: policy, force: true).policy
    }

    @Test("a rule the person switches on again stays on through further downloads, and follows nobody")
    func switchedOnAfterBothHadItOffStaysOn() async throws {
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        var policy = try await switchedOffByBoth(updater)
        policy.rules[0].enabled = true
        for off in [true, false, true] {
            serveRule(off: off)
            policy = try await updater.update(id: "s1", policy: policy, force: true).policy
            #expect(try isOn(policy))
        }
    }

    @Test("a rule the person switched off stays off when the publisher switches its own off and on again")
    func switchedOffByBothStaysOff() async throws {
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        var policy = try await switchedOffByBoth(updater)
        for off in [true, false] {
            serveRule(off: off)
            policy = try await updater.update(id: "s1", policy: policy, force: true).policy
            #expect(try !isOn(policy))
        }
    }

    @Test("a lost group comes back as the publisher shipped it")
    func lostGroupComesBackAsShipped() async throws {
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        _ = try await switchedOffByBoth(updater)
        let lost = Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true)])
        let restored = try #require(try await updater.restoringLastGood(id: "s1", in: lost))
        #expect(try !isOn(restored))
        net.reset { _ in .init(status: 304) }
        let unchanged = try await updater.prepare(id: "s1", policy: lost, asked: true)
        #expect(try !isOn(unchanged.policy))
    }

    /// Lists saved before it was noted who switched a rule load as before, and nothing that was off comes on by itself.
    @Test("a rule switched off before a note of the person's switches was kept stays off")
    func listSavedWithoutANoteKeepsRulesOff() async throws {
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        let policy = try await switchedOffByBoth(updater)
        try SubscriptionStore(directory: dir, fileSystem: fileSystem).mutate { $0[0].state.switchedByUser = nil }
        serveRule(off: false)
        #expect(try !isOn(try await updater.update(id: "s1", policy: policy, force: true).policy))
    }

    @Test("a publisher editing a rule's note leaves what the person switched")
    func editedNoteLeavesThePersonsSwitch() async throws {
        func serve(note: String) {
            let body =
                #"{"name":"x","rules":[{"action":"deny","process":"any","remote-domains":"ads.example","notes":"\#(note)"},"#
                + #"{"action":"allow","process":"any","remote-domains":"ok.example","notes":"\#(note)"}]}"#
            net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8)) }
        }
        serve(note: "Ads")
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        try await updater.add(config(kind: .ruleGroup))
        var policy = try await updater.update(id: "s1", policy: Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true)])).policy
        for index in policy.rules.indices { policy.rules[index].enabled = policy.rules[index].action == .allow }
        serve(note: "Ads and trackers")
        policy = try await updater.update(id: "s1", policy: policy, force: true).policy
        #expect(policy.rules.count == 2)
        #expect(policy.rules.allSatisfy { $0.notes == "Ads and trackers" })
        #expect(policy.rules.first { $0.action == .deny }?.enabled == false, "switched off by the person")
        #expect(policy.rules.first { $0.action == .allow }?.enabled != false, "switched on by the person")
    }

    @Test("an injected .lsrules parser is used and new allow rules arrive disabled")
    func lsrulesInjectedParserAndNewAllowRulesDisabled() async throws {
        let group = LockedBox<String?>(nil)
        let parser: LSRulesParser = { data, groupID in
            group.value = groupID
            var allow = Rule(id: "r-allow", action: .allow, destination: Destination(.domain, "ok.example.com"))
            var deny = Rule(id: "r-deny", action: .deny, destination: Destination(.domain, "bad.example.com"))
            allow.groupID = groupID
            deny.groupID = groupID
            return [allow, deny]
        }
        net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"name":"x","rules":[]}"#.utf8)) }
        let u = try makeUpdater(lsrules: parser)
        try await u.add(config(kind: .ruleGroup))
        let r = try await u.update(id: "s1", policy: Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: false)]))
        #expect(group.value == "g1")
        #expect(r.outcome == .updated(ruleCount: 2))
        #expect(r.policy.rules.first { $0.id == "r-allow" }?.enabled == false)
        #expect(r.policy.rules.first { $0.id == "r-deny" }?.enabled != false)
    }

    @Test("the PolicyCore parser imports a real document")
    func lsrulesPolicyCoreParserImportsRealDocument() async throws {
        let body =
            #"{"name":"Updates","rules":[{"action":"allow","process":"/Applications/LaunchBar.app/Contents/MacOS/LaunchBar","#
            + #""remote-hosts":"sw-update.obdev.at"},{"action":"deny","process":"any","remote-domains":["bad.example.com"]}],"future-key":1}"#
        net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8)) }
        let u = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        try await u.add(config(kind: .ruleGroup))
        let r = try await u.update(id: "s1", policy: Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: false)]))
        #expect(r.outcome == .updated(ruleCount: 2))
        #expect(r.policy.rules.allSatisfy { $0.groupID == "g1" })
    }

    @Test("a rule group without a parser, a domain list for it, or allow rules in a blocklist fail")
    func lsrulesWithoutParserOrForBlocklistWithAllowFails() async throws {
        net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8)) }
        let u = try makeUpdater(lsrules: nil)
        try await u.add(config(kind: .ruleGroup))
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        let m = try #require(r.outcome.failureMessage, "expected failure")
        #expect(m.contains("parser"), "\(m)")
        // Domain list for a rule group is rejected too.
        net.reset { _ in self.text("ads.example.com\n") }
        clock.advance(by: 100_000)
        let r2 = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(r2.outcome.failureMessage != nil, "expected failure")
        // Blocklist kind with allow rules in .lsrules
        let dir2 = URL(fileURLWithPath: "/subs-2")
        try fileSystem.createDirectory(dir2, mode: 0o700)
        let p: LSRulesParser = { _, g in
            var a = Rule(id: "x", action: .allow, destination: Destination(.domain, "a.example"))
            a.groupID = g
            return [a]
        }
        let u2 = try makeUpdater(lsrules: p, directory: dir2)
        try await u2.add(config(kind: .blocklist))
        net.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8)) }
        let r3 = try await u2.update(id: "s1", policy: emptyPolicy())
        let m3 = try #require(r3.outcome.failureMessage, "expected failure")
        #expect(m3.contains("deny-only"), "\(m3)")
    }
}
