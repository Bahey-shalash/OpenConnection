import Foundation
import Testing
@testable import PolicyCore

/// Names a blocklist leaves out: for which names, lists, profiles and how long, on the filter's side and the DNS side.
struct ListExceptionTests {
    static let deadline = Date(timeIntervalSince1970: 1_893_492_000)
    private let before = deadline.addingTimeInterval(-1)

    /// Two lists that both name tracker.example, a deny rule of the user, and the exceptions on the first list.
    private func configuration(_ exceptions: [ListException], extra: [Rule] = []) -> Configuration {
        func entry(_ id: String, _ kind: DestinationKind, _ value: String, _ group: String) -> Rule {
            var rule = Rule(id: id, action: .deny, destination: Destination(kind, value))
            rule.groupID = group
            return rule
        }
        var first = RuleGroup(id: "first", isBlocklist: true)
        first.exceptions = exceptions
        let rules = [
            entry("f-metrics", .domain, "metrics.example", "first"), entry("f-host", .host, "one.host.example", "first"),
            entry("f-shared", .domain, "shared.example", "first"), entry("s-shared", .domain, "shared.example", "second"),
            entry("f-ip", .ip, "203.0.113.5", "first")
        ]
        return Configuration(
            policy: Policy(rules: rules + extra, groups: [first, RuleGroup(id: "second", isBlocklist: true)], mode: .silentAllow),
            profiles: [Profile(id: "home", name: "Home", mode: .silentAllow), Profile(id: "work", name: "Work", mode: .silentAllow)])
    }

    /// The rule that denies `name` on both paths, which have to agree. "none" when neither does.
    private func blocker(
        _ name: String, _ configuration: Configuration, profile: String? = nil, at now: Date? = nil, address: String = "198.51.100.1"
    ) throws -> String {
        let engine = try PolicyEngine(policy: configuration.policy(forProfile: profile))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/bin/app"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443,
            verifiedHostnames: [name], timestamp: now ?? before)
        let decision = engine.decide(flow).decision
        let dns = DNSBlockMatcher(engine: engine).decision(name: name, process: nil, now: now ?? before)?.ruleID ?? "none"
        let filter = decision.action == .deny ? decision.ruleID ?? "?" : "none"
        if address == "198.51.100.1" { #expect(dns == filter, "\(name): DNS and filter disagree") }
        return filter
    }

    struct Row: Sendable, CustomTestStringConvertible {
        let name: String
        let exception: ListException
        let blocker: String
        var testDescription: String { "\(exception.name)\(exception.includesSubdomains == true ? " and below" : ""): \(name) is blocked by \(blocker)" }
    }
    static let rows: [Row] = [
        Row(name: "login.metrics.example", exception: ListException(id: "e", name: "Login.Metrics.Example."), blocker: "none"),
        Row(name: "LOGIN.metrics.example.", exception: ListException(id: "e", name: "login.metrics.example"), blocker: "none"),
        Row(name: "x.login.metrics.example", exception: ListException(id: "e", name: "login.metrics.example"), blocker: "f-metrics"),
        Row(name: "metrics.example", exception: ListException(id: "e", name: "login.metrics.example"), blocker: "f-metrics"),
        Row(name: "notlogin.metrics.example", exception: ListException(id: "e", name: "login.metrics.example"), blocker: "f-metrics"),
        Row(name: "x.login.metrics.example", exception: ListException(id: "e", name: "login.metrics.example", includesSubdomains: true), blocker: "none"),
        Row(
            name: "xlogin.metrics.example", exception: ListException(id: "e", name: "login.metrics.example", includesSubdomains: true), blocker: "f-metrics"),
        Row(name: "one.host.example", exception: ListException(id: "e", name: "one.host.example"), blocker: "none"),
        Row(name: "shared.example", exception: ListException(id: "e", name: "shared.example"), blocker: "s-shared")
    ]
    @Test("an exception takes one list's match for one name away and nothing else", arguments: rows)
    func anExceptionTakesOneListsMatchAway(row: Row) throws {
        #expect(try blocker(row.name, configuration([row.exception])) == row.blocker)
    }

    @Test("an exception allows nothing: a deny rule, a deny mode and an address entry still block")
    func anExceptionAllowsNothing() throws {
        let exception = ListException(id: "e", name: "login.metrics.example")
        let mine = Rule(id: "mine", action: .deny, destination: Destination(.host, "login.metrics.example"))
        #expect(try blocker("login.metrics.example", configuration([exception], extra: [mine])) == "mine")
        #expect(try blocker("login.metrics.example", configuration([exception]), address: "203.0.113.5") == "f-ip")
        var strict = configuration([exception])
        strict.policy.mode = .silentDeny
        var engine = try PolicyEngine(policy: strict.policy(forProfile: nil))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/bin/app"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "198.51.100.1",
            verifiedHostnames: ["login.metrics.example"], timestamp: before)
        let decision = engine.evaluate(flow)
        #expect(decision.action == .deny)
        #expect(decision.ruleID == nil, "the mode denies, not a list")
    }

    @Test("an exception ends exactly at its date")
    func anExceptionEndsExactlyAtItsDate() throws {
        let limited = configuration([ListException(id: "e", name: "login.metrics.example", expiresAt: Self.deadline)])
        #expect(try blocker("login.metrics.example", limited, at: before) == "none")
        #expect(try blocker("login.metrics.example", limited, at: Self.deadline) == "f-metrics")
        #expect(try blocker("login.metrics.example", limited, at: Self.deadline.addingTimeInterval(86_400)) == "f-metrics")
    }

    @Test("an exception for a profile holds only there")
    func anExceptionForAProfileHoldsOnlyThere() throws {
        let bound = configuration([ListException(id: "e", name: "login.metrics.example", profiles: ["work", "gone"])])
        #expect(try blocker("login.metrics.example", bound, profile: "work") == "none")
        #expect(try blocker("login.metrics.example", bound, profile: "home") == "f-metrics")
        #expect(try blocker("login.metrics.example", bound) == "f-metrics", "no profile is in force")
        let everywhere = configuration([ListException(id: "e", name: "login.metrics.example")])
        for profile in [nil, "home", "work"] { #expect(try blocker("login.metrics.example", everywhere, profile: profile) == "none") }
        // A policy nobody resolved for a profile must not unblock more than the exception says.
        let raw = try PolicyEngine(policy: bound.policy)
        #expect(DNSBlockMatcher(engine: raw).decision(name: "login.metrics.example", process: nil, now: before)?.ruleID == "f-metrics")
    }

    @Test(
        "an exception that cannot hold is refused",
        arguments: [
            [ListException(id: "", name: "a.example")], [ListException(id: "e", name: "bad name")], [ListException(id: "e", name: "a..example")],
            [ListException(id: "e", name: "a.example", profiles: [])], [ListException(id: "e", name: "a.example"), ListException(id: "e", name: "b.example")]
        ])
    func anExceptionThatCannotHoldIsRefused(exceptions: [ListException]) {
        #expect(throws: PolicyError.self) { try configuration(exceptions).validate() }
    }
    @Test("only a blocklist has exceptions")
    func onlyABlocklistHasExceptions() {
        var group = RuleGroup(id: "g")
        group.exceptions = [ListException(id: "e", name: "a.example")]
        #expect(throws: PolicyError.self) { try PolicyValidator.validate(Policy(rules: [], groups: [group])) }
    }

    @Test("exceptions survive the configuration file and a lossless backup, and a plain export says they are lost")
    func exceptionsSurviveTheirFiles() throws {
        let exceptions = [
            ListException(id: "e", name: "login.metrics.example", includesSubdomains: true, profiles: ["work"], expiresAt: Self.deadline),
            ListException(id: "plain", name: "shared.example")
        ]
        let saved = configuration(exceptions)
        let read = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(saved))
        #expect(read.policy.groups?.first?.exceptions == exceptions)
        let lossless = try LSBackup.export(saved, options: LSBackupExportOptions(exportDate: before, includeCloneExtensions: true))
        let restored = try LSBackup.import(lossless.data, options: LSBackupImportOptions(now: before))
        let first = restored.configuration.policy.groups?.first { $0.id == "first" }
        #expect(first?.exceptions == exceptions)
        let plain = try LSBackup.export(saved, options: LSBackupExportOptions(exportDate: before))
        #expect(plain.report.findings(of: .lossy).contains { $0.key == "exceptions" })
    }

    @Test("a backup's damaged exception is dropped, not widened")
    func aDamagedExceptionIsDropped() throws {
        let entries = [
            #"{"id": "a", "name": "a.example", "expiresAt": "soon"}"#, #"{"id": "b", "name": "b.example", "profiles": "work"}"#, #"{"name": "c.example"}"#,
            #"{"id": "d", "name": "d.example"}"#
        ]
        let lossless = try LSBackup.export(configuration([]), options: LSBackupExportOptions(exportDate: before, includeCloneExtensions: true))
        var document = try #require(try JSONSerialization.jsonObject(with: lossless.data) as? [String: Any])
        var ext = try #require(document["x-openconnection"] as? [String: Any])
        ext["listExceptions"] = ["first": try JSONSerialization.jsonObject(with: Data("[\(entries.joined(separator: ","))]".utf8)), "gone": []]
        document["x-openconnection"] = ext
        let restored = try LSBackup.import(JSONSerialization.data(withJSONObject: document), options: LSBackupImportOptions(now: before))
        let first = restored.configuration.policy.groups?.first { $0.id == "first" }
        #expect(first?.exceptions?.map(\.id) == ["d"])
    }
}
