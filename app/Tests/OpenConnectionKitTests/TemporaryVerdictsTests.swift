import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The verdicts of the Control Center: an ordinary rule with a date, made from a connection, a program or a row of the Monitor.
@MainActor struct TemporaryVerdictsTests {
    private let codium = "/Applications/VSCodium.app/Contents/MacOS/Electron"
    private let ssh = "/usr/bin/ssh"

    private func connection(host: String? = "tracker.example.net") -> MonitorConnection {
        MonitorConnection(
            id: "c1", processPath: "/usr/bin/curl", host: host, remoteAddress: "203.0.113.4", outcome: .denied,
            firstSeen: Date(timeIntervalSince1970: 1_800_000_000))
    }
    private func viaConnection(_ id: String, host: String, via: String? = nil) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: codium, host: host, remoteAddress: "192.0.2.1", firstSeen: Date(timeIntervalSince1970: 1_000_000),
            lastSeen: Date(timeIntervalSince1970: 1_000_000), sent: 10, via: via)
    }

    @Test("allowing for five minutes makes an ordinary timed rule with its origin")
    func allowingForFiveMinutesMakesAnOrdinaryTimedRuleWithItsOrigin() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        let v = TemporaryVerdicts(store: store)
        #expect(v.allowTemporarily(connection: connection()))
        let r = try #require(store.rules.first)
        #expect(r.id.hasPrefix(TemporaryVerdicts.originPrefix))
        #expect(r.action == .allow)
        #expect(r.lifetime?.kind == .untilDate)
        #expect(r.lifetime?.deadline == clock.now().addingTimeInterval(300))
        #expect(r.destination?.kind == .host)
        #expect(r.destination?.value == "tracker.example.net")
        #expect(r.process?.path == "/usr/bin/curl")
        #expect(r.priority == 1, "a timed verdict beats ordinary rules and blocklist entries")
        #expect(throws: Never.self) { try store.configuration.validate() }
        #expect(v.active.count == 1)
        #expect(v.active[0].action == .allow)
        #expect(v.active[0].remaining(at: clock.now()) == 300)
        clock.advance(by: 120)
        #expect(v.active[0].remaining(at: clock.now()) == 180)
        clock.advance(by: 181)
        #expect(v.active.isEmpty, "an expired verdict leaves the list")
    }

    @Test("denying a program for five minutes can be cancelled")
    func denyingAProgramForFiveMinutesCanBeCancelled() throws {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        #expect(v.denyTemporarily(processPath: "/Applications/A.app/Contents/MacOS/A"))
        let r = try #require(store.rules.first)
        #expect(r.action == .deny)
        #expect(r.destination == nil)
        #expect(r.process?.path == "/Applications/A.app/Contents/MacOS/A")
        #expect(v.active.first?.title == "A")
        v.cancel(r.id)
        #expect(store.rules.isEmpty)
        #expect(v.active.isEmpty)
    }

    @Test("the address is used when there is no verified name, and rows have their levels")
    func addressIsUsedWhenThereIsNoVerifiedNameAndRowsHaveTheirLevels() throws {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        #expect(v.allowTemporarily(connection: connection(host: nil)))
        #expect(store.rules.last?.destination?.kind == .ip)
        #expect(store.rules.last?.destination?.value == "203.0.113.4")
        let c = connection()
        let domain = try v.rule(action: .deny, connections: [c], level: .domain, title: "example.net", duration: .fiveMinutes)
        #expect(domain.destination?.kind == .domain)
        #expect(domain.process?.path == "/usr/bin/curl")
        let two = [c, MonitorConnection(id: "c2", processPath: "/usr/bin/ssh", remoteAddress: "203.0.113.4", firstSeen: Date())]
        let several = try v.rule(action: .deny, connections: two, level: .domain, title: "example.net", duration: .fiveMinutes)
        #expect(several.process == nil, "several processes: the verdict is about the domain")
    }

    @Test("until logout needs the session and permanent is an ordinary rule")
    func untilLogoutNeedsTheSessionAndPermanentIsAnOrdinaryRule() throws {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        #expect(throws: (any Error).self) {
            try v.rule(action: .allow, connections: [connection()], level: .host, title: "x.example.com", duration: .untilLogout)
        }
        v.loginSessionID = { "audit-session:9" }
        let r = try v.rule(action: .allow, connections: [connection()], level: .host, title: "x.example.com", duration: .untilLogout)
        #expect(r.lifetime?.kind == .untilLogout)
        #expect(r.lifetime?.token == "audit-session:9")
        let p = try v.rule(action: .deny, connections: [connection()], level: .host, title: "x.example.com", duration: .permanent)
        #expect(p.lifetime == nil)
        #expect(!p.id.hasPrefix(TemporaryVerdicts.originPrefix))
        #expect(p.priority == 0)
    }

    @Test("locked editing reports instead of failing silently")
    func lockedEditingReportsInsteadOfFailingSilently() {
        let store = makeStore()
        store.settings.security.allowRuleEditing = false
        let v = TemporaryVerdicts(store: store)
        #expect(!v.denyTemporarily(processPath: "/usr/bin/curl"))
        #expect(v.lastError != nil)
        #expect(store.rules.isEmpty)
    }

    @Test("a Monitor row applies a verdict to its connections")
    func monitorRowAppliesAVerdictToItsConnections() async throws {
        let store = makeStore()
        let v = TemporaryVerdicts(store: store)
        let m = MonitorScreenModel()
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        let ts = Date(timeIntervalSince1970: 1_800_000_000)
        m.feed.clock = ManualClock(now: ts)
        let t = FakeTraffic()
        m.feed.trafficSource = t
        t.rows = [try FakeTraffic.row("1", process: "/usr/bin/curl", host: "a.example.org", domain: "example.org", lastSeen: Int64(ts.timeIntervalSince1970))]
        await m.refresh()
        let row = try #require(m.rows.first)
        #expect(v.apply(action: .deny, row: row, in: m, duration: .fiveMinutes))
        #expect(store.rules.first?.process?.path == "/usr/bin/curl")
    }

    @Test("a rule from a via row covers only that helper")
    func ruleFromAViaRowCoversOnlyThatHelper() throws {
        let v = TemporaryVerdicts(store: makeStore())
        let r = try v.rule(
            action: .deny, connections: [viaConnection("2", host: "vcs.example.edu", via: ssh)], level: .domain, title: "example.edu", via: ssh,
            duration: .permanent)
        #expect(r.process?.path == codium)
        #expect(r.helper?.path == ssh)
        #expect(r.destination?.value == "example.edu")
        let plain = try v.rule(action: .deny, connections: [viaConnection("1", host: "open-vsx.org")], level: .process, title: "Electron", duration: .permanent)
        #expect(plain.helper == nil)
    }

    /// Pins invariants.md D15: a Control Center verdict rule is `controlcenter:` plus a UUID, found again by that prefix.
    @Test("a Control Center verdict rule carries the prefix that temporary verdicts find it by")
    func controlCenterVerdictRuleCarriesThePrefixThatTemporaryVerdictsFindItBy() throws {
        #expect(TemporaryVerdicts.originPrefix == "controlcenter:")
        let store = makeStore()
        let verdicts = TemporaryVerdicts(store: store)
        let connection = MonitorConnection(id: "c", processPath: "/usr/bin/curl", host: "tracker.example.net", remoteAddress: "203.0.113.4", firstSeen: Date())
        let timed = try verdicts.rule(action: .deny, connections: [connection], level: .host, title: "t", duration: .fiveMinutes)
        #expect(timed.id.hasPrefix("controlcenter:"))
        expectUpperCaseUUID(String(timed.id.dropFirst("controlcenter:".count)), "the part after the prefix")
        let permanent = try verdicts.rule(action: .deny, connections: [connection], level: .host, title: "t", duration: .permanent)
        #expect(!permanent.id.hasPrefix("controlcenter:"), "a permanent verdict is an ordinary rule")
        expectUpperCaseUUID(permanent.id, "a permanent verdict's ID")
        #expect(verdicts.allowTemporarily(connection: connection))
        #expect(verdicts.active.count == 1, "only the prefixed, dated rule is a timer")
        #expect(try #require(store.rules.first).id.hasPrefix("controlcenter:"))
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
        #expect(store.rules.contains { $0.id == "block-1" }, "the block stays, outranked")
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
}
