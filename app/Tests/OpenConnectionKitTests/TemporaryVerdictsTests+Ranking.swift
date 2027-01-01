import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Which rule wins after a verdict: the new one over what decided the connection, and no further than the person asked.
extension TemporaryVerdictsTests {
    private var codium: String { "/Applications/VSCodium.app/Contents/MacOS/Electron" }
    private var ssh: String { "/usr/bin/ssh" }

    private func connection() -> MonitorConnection {
        MonitorConnection(
            id: "c1", processPath: "/usr/bin/curl", host: "tracker.example.net", remoteAddress: "203.0.113.4", outcome: .denied,
            firstSeen: Date(timeIntervalSince1970: 1_800_000_000))
    }
    private func viaConnection(_ id: String, host: String, via: String? = nil) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: codium, host: host, remoteAddress: "192.0.2.1", firstSeen: Date(timeIntervalSince1970: 1_000_000),
            lastSeen: Date(timeIntervalSince1970: 1_000_000), sent: 10, via: via)
    }

    /// What the engine says about `flow` under the rules of `store`.
    private func verdict(_ flow: Flow, _ store: RuleStore) throws -> Action {
        var engine = try PolicyEngine(policy: store.configuration.policy(forProfile: nil))
        return engine.evaluate(flow).action
    }
    private func flow(_ path: String, _ identifier: String, host: String, at now: Date) -> Flow {
        var flow = Flow(
            id: "f", process: ProcessIdentity(path: path, codeIdentifier: identifier), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.4", remotePort: 443, timestamp: now)
        flow.verifiedHostnames = [host]
        return flow
    }

    /// A question answered with Block leaves a rule that names the program more closely than Home's rule does, or just as closely.
    @Test(
        "allowing what a rule blocked lets it through",
        arguments: [VerdictDuration.permanent, .fiveMinutes], [(nil, 0), ("com.apple.curl", 0), ("com.apple.curl", 1)] as [(String?, Int)])
    func allowingWhatARuleBlockedLetsItThrough(_ duration: VerdictDuration, _ blocker: (identifier: String?, priority: Int)) throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let v = TemporaryVerdicts(store: store)
        var block = domainRule(.deny, "example.org", id: "block-1")
        block.process = IdentityPattern(path: "/usr/bin/curl", codeIdentifier: blocker.identifier)
        block.destination = Destination(.host, "tracker.example.net")
        block.priority = blocker.priority
        try store.add(block)
        let asked = flow("/usr/bin/curl", "com.apple.curl", host: "tracker.example.net", at: clock.now())
        #expect(try verdict(asked, store) == .deny)
        var blocked = connection()
        blocked.ruleID = "block-1"
        #expect(v.allowBlocked(blocked, duration: duration))
        #expect(try verdict(asked, store) == .allow)
        #expect(store.rules.contains { $0.id == "block-1" } == (duration == .fiveMinutes), "for good the block gives way, else it is outranked")
    }

    @Test("allowing a whole app leaves a block about one place in force")
    func allowingAWholeAppLeavesABlockAboutOnePlaceInForce() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let v = TemporaryVerdicts(store: store)
        var block = domainRule(.deny, "example.org", id: "block-1")
        block.process = IdentityPattern(path: "/usr/bin/curl")
        block.destination = Destination(.host, "tracker.example.net")
        try store.add(block)
        var blocked = connection()
        blocked.ruleID = "block-1"
        let whole = try v.rule(action: .allow, connections: [blocked], level: .process, title: "curl", duration: .permanent)
        try store.add(whole)
        #expect(try verdict(flow("/usr/bin/curl", "com.apple.curl", host: "tracker.example.net", at: clock.now()), store) == .deny)
    }

    /// Home's "Allow" on a connection `ssh` opened for an editor.
    @Test("allowing what a helper was refused lets that helper through, and only it")
    func allowingWhatAHelperWasRefusedLetsThatHelperThrough() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let v = TemporaryVerdicts(store: store)
        var block = domainRule(.deny, "example.org", id: "block-1")
        block.process = IdentityPattern(path: codium)
        block.helper = IdentityPattern(path: ssh, codeIdentifier: "com.apple.ssh")
        block.destination = Destination(.host, "git.example.org")
        try store.add(block)
        var asked = flow(codium, "com.vscodium", host: "git.example.org", at: clock.now())
        asked.helper = ProcessIdentity(path: ssh, codeIdentifier: "com.apple.ssh")
        #expect(try verdict(asked, store) == .deny)
        var connection = viaConnection("2", host: "git.example.org", via: ssh)
        connection.ruleID = "block-1"
        #expect(v.allowBlocked(connection, duration: .permanent))
        #expect(try verdict(asked, store) == .allow)
        #expect(v.allowance(for: connection, listed: false) != nil)
        asked.helper = nil
        #expect(try verdict(asked, store) != .allow, "the editor itself got no rule")
    }

    private var tool: String { "/Applications/Tool.app/Contents/MacOS/Tool" }
    private var signature: CodeSignatureInfo { CodeSignatureInfo(identifier: "com.example.tool", teamIdentifier: "ABCDE12345") }

    /// A store with a rule about the whole of `tool`, a site the person blocked and a blocklist, and the verdicts over it.
    private func blocked(_ action: Action = .deny, priority: Int, bySignature: Bool) throws -> (RuleStore, TemporaryVerdicts) {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        v.readSignature = { [signature] _ in signature }
        var whole = domainRule(action, "unused.example", id: "whole-1")
        whole.destination = nil
        whole.priority = priority
        whole.process =
            bySignature
            ? IdentityPattern(codeIdentifier: "com.example.tool", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
            : IdentityPattern(path: tool)
        try store.add(whole)
        try store.repository.blockSite("tracked.example.com")
        let list = try store.addGroup(name: "Ads", isBlocklist: true)
        var entry = domainRule(.deny, "ads.example.net", id: "entry-1")
        entry.destination = Destination(.domain, "ads.example.net")
        entry.groupID = list.id
        try store.add(entry)
        return (store, v)
    }
    private func toolFlow(to host: String, _ store: RuleStore) -> Flow {
        var flow = Flow(
            id: "f",
            process: ProcessIdentity(path: tool, codeIdentifier: "com.example.tool", teamIdentifier: "ABCDE12345", signatureTrusted: true),
            userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.4", remotePort: 443, timestamp: store.now)
        flow.verifiedHostnames = [host]
        return flow
    }
    private func decided(by rule: String, host: String) -> MonitorConnection {
        MonitorConnection(
            id: "c", processPath: tool, host: host, remoteAddress: "203.0.113.4", outcome: .denied, ruleID: rule, firstSeen: Date(timeIntervalSince1970: 1))
    }
    private func give(_ action: Action, _ v: TemporaryVerdicts, _ duration: VerdictDuration) -> Bool {
        let c = decided(by: "whole-1", host: "files.example.org")
        return v.apply(action: action, connections: [c], level: .process, title: "Tool", duration: duration)
    }

    @Test(
        "allowing an app for good replaces its block and leaves the blocked sites and lists in force",
        arguments: [0, 1, 2], [false, true])
    func allowingAnAppForGoodLeavesBlockedSitesAndListsInForce(_ priority: Int, _ bySignature: Bool) throws {
        let (store, v) = try blocked(priority: priority, bySignature: bySignature)
        let history = ChangeHistory(repository: store.repository, clock: ManualClock())
        #expect(history.perform("Allow") { give(.allow, v, .permanent) })
        #expect(v.lastError == nil)
        #expect(try verdict(toolFlow(to: "files.example.org", store), store) == .allow)
        #expect(try verdict(toolFlow(to: "tracked.example.com", store), store) == .deny)
        #expect(try verdict(toolFlow(to: "ads.example.net", store), store) == .deny)
        #expect(!store.rules.contains { $0.id == "whole-1" })
        history.undo()
        #expect(try verdict(toolFlow(to: "files.example.org", store), store) == .deny, "one step takes it back")
        #expect(store.rules.contains { $0.id == "whole-1" })
    }

    @Test("blocking an app for good replaces the rule that allowed it", arguments: [0, 2], [false, true])
    func blockingAnAppForGoodReplacesItsAllowRule(_ priority: Int, _ bySignature: Bool) throws {
        let (store, v) = try blocked(.allow, priority: priority, bySignature: bySignature)
        #expect(give(.deny, v, .permanent))
        #expect(try verdict(toolFlow(to: "files.example.org", store), store) == .deny)
        #expect(!store.rules.contains { $0.id == "whole-1" })
    }

    @Test("a verdict with an end still outranks the block and keeps it", arguments: [VerdictDuration.fiveMinutes, .untilLogout], [0, 2])
    func aVerdictWithAnEndOutranksTheBlockAndKeepsIt(_ duration: VerdictDuration, _ priority: Int) throws {
        let (store, v) = try blocked(priority: priority, bySignature: true)
        v.loginSessionID = { "session" }
        let rule = try v.rule(
            action: .allow, connections: [decided(by: "whole-1", host: "files.example.org")], level: .process, title: "Tool", duration: duration)
        #expect(rule.priority == max(1, min(priority + 1, 2)))
        #expect(give(.allow, v, duration))
        #expect(store.rules.contains { $0.id == "whole-1" })
    }

    @Test("a block that this may not remove is kept, and said")
    func aBlockThatMayNotBeRemovedIsKeptAndSaid() throws {
        let (store, v) = try blocked(priority: 0, bySignature: false)
        var hidden = domainRule(.allow, "unused.example", id: "hide-1")
        hidden.process = IdentityPattern(path: tool)
        hidden.destination = nil
        hidden.presentation = .hideFromMonitor
        try store.add(hidden)
        let group = try store.addGroup(name: "Mine", isBlocklist: false)
        var grouped = domainRule(.deny, "unused.example", id: "group-1")
        grouped.process = IdentityPattern(path: tool)
        grouped.destination = nil
        grouped.priority = 2
        grouped.groupID = group.id
        try store.add(grouped)
        #expect(!give(.allow, v, .permanent))
        #expect(v.lastError?.contains("Tool") == true, "\(v.lastError ?? "nil")")
        #expect(store.rules.contains { $0.id == "group-1" })
        #expect(store.rules.contains { $0.id == "hide-1" })
    }

    @Test("a block for everything that says so with 'any server' counts as one")
    func aBlockForAnyServerCountsAsABlockForEverything() throws {
        let (store, v) = try blocked(priority: 2, bySignature: false)
        var imported = try #require(store.rules.first { $0.id == "whole-1" })
        imported.destination = Destination(.any)
        try store.update(imported)
        #expect(v.allowBlocked(decided(by: "whole-1", host: "files.example.org"), duration: .permanent))
        #expect(try verdict(toolFlow(to: "files.example.org", store), store) == .allow)
        #expect(try verdict(toolFlow(to: "other.example.org", store), store) == .deny)
    }

    @Test(
        "allowing one place for good wins over the rule that decided it and reaches no other place",
        arguments: [Destination(.domain, "example.org"), Destination(.localNetwork)], [0, 1])
    func allowingOnePlaceForGoodWinsOverTheDecidingRule(_ destination: Destination, _ priority: Int) throws {
        let (store, v) = try blocked(.allow, priority: 0, bySignature: false)
        try store.delete(ruleIDs: ["whole-1"])
        var block = domainRule(.deny, "example.org", id: "block-1")
        block.process = IdentityPattern(codeIdentifier: "com.example.tool", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        block.destination = destination
        block.priority = priority
        try store.add(block)
        let local = destination.kind == .localNetwork
        var c = decided(by: "block-1", host: "files.example.org")
        if local { (c.host, c.remoteAddress) = (nil, "192.168.1.9") }
        var asked = toolFlow(to: "files.example.org", store)
        if local { (asked.verifiedHostnames, asked.remoteAddress, asked.isLocalNetwork) = (nil, "192.168.1.9", true) }
        #expect(try verdict(asked, store) == .deny)
        #expect(v.allowBlocked(c, duration: .permanent))
        #expect(try verdict(asked, store) == .allow)
        #expect(try verdict(toolFlow(to: "tracked.example.com", store), store) != .allow)
        #expect(try verdict(toolFlow(to: "ads.example.net", store), store) == .deny)
    }

    /// Above the regular priority a rule passes every list, so it goes no higher than it has to.
    @Test("allowing a place that a broader rule blocked at the regular priority stays regular")
    func allowingAPlaceABroaderRuleBlockedStaysRegular() throws {
        let (store, v) = try blocked(.allow, priority: 0, bySignature: false)
        var block = domainRule(.deny, "example.org", id: "block-1")
        block.process = IdentityPattern(path: tool)
        block.destination = Destination(.domain, "example.org")
        try store.add(block)
        let rule = try v.rule(
            action: .allow, connections: [decided(by: "block-1", host: "files.example.org")], level: .host, title: "files.example.org", duration: .permanent)
        #expect(rule.priority == 0)
    }

    private func place(_ action: Action, _ host: String, priority: Int = 0, id: String) -> Rule {
        var rule = domainRule(action, "unused.example", id: id)
        rule.process = IdentityPattern(path: tool)
        rule.destination = Destination(.host, host)
        rule.priority = priority
        return rule
    }

    /// As on the Apps page: a place allowed one at a time, even one lifted over an old block, does not stay open.
    @Test("blocking an app for good leaves no place open, and allowing it again opens it", arguments: [0, 2])
    func blockingAnAppForGoodLeavesNoPlaceOpen(_ priority: Int) throws {
        let (store, v) = try blocked(.allow, priority: 0, bySignature: false)
        try store.add(place(.allow, "files.example.org", priority: priority, id: "allow-host"))
        #expect(give(.deny, v, .permanent))
        #expect(try verdict(toolFlow(to: "files.example.org", store), store) == .deny)
        #expect(give(.allow, v, .permanent))
        #expect(try verdict(toolFlow(to: "other.example.org", store), store) == .allow)
        #expect(try verdict(toolFlow(to: "tracked.example.com", store), store) == .deny)
        #expect(try verdict(toolFlow(to: "ads.example.net", store), store) == .deny)
    }

    @Test("blocking an app for good closes a place a helper of it was allowed above the block")
    func blockingAnAppForGoodClosesWhatAHelperWasAllowed() throws {
        let (store, v) = try blocked(.allow, priority: 0, bySignature: false)
        var through = place(.allow, "files.example.org", priority: 2, id: "allow-via")
        through.helper = IdentityPattern(path: ssh)
        try store.add(through)
        #expect(give(.deny, v, .permanent))
        var asked = toolFlow(to: "files.example.org", store)
        asked.helper = ProcessIdentity(path: ssh)
        #expect(try verdict(asked, store) == .deny)
    }

    @Test("verdicts for one place replace each other instead of piling up")
    func verdictsForOnePlaceReplaceEachOther() throws {
        let (store, v) = try blocked(.allow, priority: 0, bySignature: false)
        try store.delete(ruleIDs: ["whole-1"])
        // Neither connection names a rule yet: right after a verdict nothing has been decided by it.
        let c = MonitorConnection(id: "c", processPath: tool, host: "files.example.org", remoteAddress: "203.0.113.4", firstSeen: store.now)
        for action in [Action.deny, .allow, .deny, .allow, .deny, .allow] {
            #expect(v.apply(action: action, connections: [c], level: .host, title: "files.example.org", duration: .permanent))
            #expect(try verdict(toolFlow(to: "files.example.org", store), store) == action)
            let own = store.rules.firsts.filter { $0.destination?.value == "files.example.org" }
            #expect(own.map(\.priority) == [0])
        }
    }

    @Test("a verdict with an end leaves the rule for good, which is back after it")
    func aVerdictWithAnEndLeavesTheRuleForGood() throws {
        let (store, v) = try blocked(.allow, priority: 0, bySignature: false)
        try store.add(place(.deny, "files.example.org", id: "block-host"))
        let c = decided(by: "block-host", host: "files.example.org")
        #expect(v.apply(action: .allow, connections: [c], level: .host, title: "files.example.org", duration: .fiveMinutes))
        #expect(store.rules.contains { $0.id == "block-host" })
        #expect(try verdict(toolFlow(to: "files.example.org", store), store) == .allow)
        #expect(v.apply(action: .deny, connections: [c], level: .host, title: "files.example.org", duration: .fiveMinutes))
        #expect(try verdict(toolFlow(to: "files.example.org", store), store) == .deny)
        #expect(store.rules.firsts.filter { $0.lifetime != nil }.map(\.action) == [.deny], "the timed allow gave way")
    }

    @Test("a verdict that cannot win says so")
    func aVerdictThatCannotWinSaysSo() throws {
        let (store, v) = try blocked(.allow, priority: 0, bySignature: false)
        let group = try store.addGroup(name: "Mine", isBlocklist: false)
        var block = place(.deny, "files.example.org", priority: 2, id: "group-block")
        block.groupID = group.id
        // Named as the verdict names it: else the verdict names it more closely and wins.
        block.process = IdentityPattern(codeIdentifier: "com.example.tool", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        try store.add(block)
        let c = decided(by: "group-block", host: "files.example.org")
        #expect(!v.apply(action: .allow, connections: [c], level: .host, title: "files.example.org", duration: .permanent))
        #expect(v.lastError?.contains("Tool") == true, "\(v.lastError ?? "nil")")
        #expect(store.rules.contains { $0.id == "group-block" })
    }
}
