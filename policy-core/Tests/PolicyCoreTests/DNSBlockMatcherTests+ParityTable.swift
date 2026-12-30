import Foundation
import Testing
@testable import PolicyCore

/// The table of `DNSBlockMatcherTests+EngineParity.swift`: matcher and engine results for one effective policy, each row naming
/// its `Divergence` where the matcher is conservative by design, and the rule builders and processes the rows use.
extension DNSBlockMatcherTests {
    /// The table, its rule builders and its fixed processes.
    enum Parity {
        /// Where the matcher and the engine disagree today on purpose (`DNSBlockMatcher`'s type comment, invariants.md N10 and N11).
        enum Divergence: String {
            /// N11: any enabled allow for the name keeps it resolving, whatever process, ports or priority it has; the filter decides per
            /// connection, so the engine may still deny. The matcher resolves where the engine denies.
            case allowForTheNameKeepsItResolving
            /// N10: a deny that names facts a DNS query does not carry (ports, transport, protocol, helper, profile, incoming) or that has no
            /// host or domain destination never blocks a name. The matcher resolves where the engine denies.
            case denyNeedsFactsTheQueryLacks
            /// N10: a deny for one program or user never blocks a name, because macOS gives every program the same answer. The matcher resolves
            /// where the engine denies.
            case answerReachesEveryProgram
            /// N10: a Once rule never blocks a name (a query cannot consume it). The matcher resolves where the engine denies.
            case onceNeverBlocks
            /// N10: the operation mode is not consulted, so Silent Deny (or an Ask winner under it) blocks no name.
            case operationModeNotConsulted
            /// N11: allows with an address destination are not consulted, because the query does not carry the answer's address. This is the
            /// one case where the matcher blocks a name the engine allows (here the connection goes to the allowed address).
            case addressAllowNotConsulted
        }

        struct Case: Sendable, CustomTestStringConvertible {
            var testDescription: String { label }
            var label: String
            var rules: [Rule]
            var name = "ads.example"
            var process = Parity.curl
            var mode = OperationMode.interactive
            var filterEnabled: Bool? = nil
            var groups: [RuleGroup] = [Parity.blocklist, Parity.mine]
            var profiles: [Profile] = [Profile(id: "home", name: "Home"), Profile(id: "work", name: "Work")]
            var activeProfile: String? = nil
            /// The rule the matcher answers with, nil when the name resolves.
            var blockedBy: String?
            var engine: Action
            var divergence: Divergence? = nil
        }

        static let firefox = ProcessIdentity(path: "/Applications/Firefox.app/Contents/MacOS/firefox", signatureTrusted: true, instanceID: "pid-ff")
        static let curl = ProcessIdentity(path: "/usr/bin/curl", signatureTrusted: true, instanceID: "pid-curl")
        static let blocklist = RuleGroup(id: "list", isBlocklist: true)
        static let mine: RuleGroup = {
            var group = RuleGroup(id: "mine")
            group.disabledInProfiles = ["work"]
            return group
        }()
        static let now = Date(timeIntervalSince1970: 1_000_000)
        static let address = "203.0.113.9"

        static func rule(
            _ id: String, _ action: Action, _ kind: DestinationKind = .any, _ value: String? = nil, priority: Int? = nil, group: String? = nil,
            process: ProcessIdentity? = nil, configure: (inout Rule) -> Void = { _ in }
        ) -> Rule {
            var rule = Rule(id: id, action: action, destination: Destination(kind, value))
            rule.priority = priority
            rule.groupID = group
            rule.process = process.map { IdentityPattern(path: $0.path) }
            configure(&rule)
            return rule
        }
        static func deny(
            _ kind: DestinationKind = .domain, _ value: String = "ads.example", id: String = "d", configure: (inout Rule) -> Void = { _ in }
        )
            -> Rule
        {
            rule(id, .deny, kind, value, configure: configure)
        }

        static let cases: [Case] = {
            let ff = firefox
            return [
                // Name matching: a domain covers itself and every name below it on a label boundary; a host only itself.
                Case(label: "domain deny, exact name", rules: [deny()], blockedBy: "d", engine: .deny),
                Case(label: "domain deny, subdomain", rules: [deny()], name: "x.y.ads.example", blockedBy: "d", engine: .deny),
                Case(label: "domain deny, no label boundary", rules: [deny()], name: "notads.example", blockedBy: nil, engine: .ask),
                Case(label: "host deny, exact name", rules: [deny(.host)], blockedBy: "d", engine: .deny),
                Case(label: "host deny, subdomain", rules: [deny(.host)], name: "x.ads.example", blockedBy: nil, engine: .ask),
                Case(
                    label: "IDN domain deny, ACE query", rules: [deny(.domain, "b\u{FC}cher.example")], name: "xn--bcher-kva.example", blockedBy: "d",
                    engine: .deny
                ),
                // Blocklist entries and the recovered gateway.
                Case(label: "blocklist entry", rules: [rule("bl", .deny, .domain, "ads.example", group: "list")], blockedBy: "bl", engine: .deny),
                Case(
                    label: "blocklist entry beats an allow-any at priority 0",
                    rules: [rule("a", .allow), rule("bl", .deny, .domain, "ads.example", group: "list")],
                    blockedBy: "bl", engine: .deny),
                Case(
                    label: "allow-any at priority 1 beats a blocklist entry",
                    rules: [rule("a", .allow, priority: 1), rule("bl", .deny, .domain, "ads.example", group: "list")],
                    blockedBy: nil, engine: .allow),
                Case(
                    label: "allow-any for another process does not save the entry",
                    rules: [rule("a", .allow, priority: 1, process: ff), rule("bl", .deny, .domain, "ads.example", group: "list")], blockedBy: "bl",
                    engine: .deny),
                Case(
                    label: "allow-any for the querying process saves the entry",
                    rules: [rule("a", .allow, priority: 1, process: ff), rule("bl", .deny, .domain, "ads.example", group: "list")], process: ff, blockedBy: nil,
                    engine: .allow),
                Case(
                    label: "disabled blocklist entry",
                    rules: [rule("bl", .deny, .domain, "ads.example", group: "list")],
                    groups: [RuleGroup(id: "list", isBlocklist: true, disabledDomains: ["ads.example"]), mine], blockedBy: nil, engine: .ask),
                Case(
                    label: "an IP allow at priority 0 keeps the ordinary verdict against a blocklist entry",
                    rules: [rule("ip", .allow, .ip, address), rule("bl", .deny, .domain, "ads.example", group: "list")], blockedBy: "bl", engine: .allow,
                    divergence: .addressAllowNotConsulted),
                // Priority and `outranksForCertain` between ordinary rules.
                Case(label: "higher-priority allow-any beats a name deny", rules: [rule("a", .allow, priority: 1), deny()], blockedBy: nil, engine: .allow),
                Case(
                    label: "higher-priority name deny beats an allow-any", rules: [rule("a", .allow, priority: 1), deny { $0.priority = 2 }], blockedBy: "d",
                    engine: .deny),
                Case(label: "allow-any at the same priority loses to a name deny", rules: [rule("a", .allow), deny()], blockedBy: "d", engine: .deny),
                Case(label: "higher-priority ask-any keeps the name resolving", rules: [rule("q", .ask, priority: 1), deny()], blockedBy: nil, engine: .ask),
                Case(
                    label: "an ask for the exact host outranks a domain deny", rules: [rule("q", .ask, .host, "ads.example"), deny()], blockedBy: nil,
                    engine: .ask),
                Case(
                    label: "an exact host allow for the process outranks a domain deny", rules: [rule("h", .allow, .host, "ads.example"), deny()],
                    blockedBy: nil,
                    engine: .allow),
                Case(
                    label: "a domain allow for the name keeps a host deny resolving although the host deny wins",
                    rules: [rule("a", .allow, .domain, "ads.example"), deny(.host)], blockedBy: nil, engine: .deny, divergence: .allowForTheNameKeepsItResolving
                ),
                Case(
                    label: "a host allow for another process keeps the name resolving",
                    rules: [rule("h", .allow, .host, "ads.example", process: ff), deny()], blockedBy: nil, engine: .deny,
                    divergence: .allowForTheNameKeepsItResolving),
                Case(
                    label: "a lower-priority host allow keeps the name resolving", rules: [rule("h", .allow, .host, "ads.example"), deny { $0.priority = 1 }],
                    blockedBy: nil, engine: .deny, divergence: .allowForTheNameKeepsItResolving),
                Case(
                    label: "an expired host allow does not",
                    rules: [rule("h", .allow, .host, "ads.example") { $0.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1)) }, deny()],
                    blockedBy: "d", engine: .deny),
                Case(
                    label: "a higher-priority IP allow for the connection's address", rules: [rule("ip", .allow, .ip, address, priority: 1), deny()],
                    blockedBy: "d",
                    engine: .allow, divergence: .addressAllowNotConsulted),
                Case(
                    label: "a higher-priority name deny beats that IP allow", rules: [rule("ip", .allow, .ip, address), deny { $0.priority = 1 }],
                    blockedBy: "d",
                    engine: .deny),
                // Disabled rules and groups, the filter switch and the operation mode.
                Case(label: "disabled rule", rules: [deny { $0.enabled = false }], blockedBy: nil, engine: .ask),
                Case(
                    label: "disabled group", rules: [deny { $0.groupID = "off" }], groups: [RuleGroup(id: "off", enabled: false)], blockedBy: nil,
                    engine: .ask),
                Case(label: "filter off", rules: [deny()], filterEnabled: false, blockedBy: nil, engine: .allow),
                Case(label: "Silent Allow still blocks a deny", rules: [deny()], mode: .silentAllow, blockedBy: "d", engine: .deny),
                Case(label: "Silent Deny with no rule", rules: [], mode: .silentDeny, blockedBy: nil, engine: .deny, divergence: .operationModeNotConsulted),
                Case(
                    label: "an Ask winner under Silent Deny", rules: [rule("q", .ask, priority: 1), deny()], mode: .silentDeny, blockedBy: nil, engine: .deny,
                    divergence: .operationModeNotConsulted),
                // Scope that a query carries (lifetime), scope the answer cannot keep to (process, user) and scope the query lacks.
                Case(label: "process-scoped deny, other process", rules: [deny { $0.process = IdentityPattern(path: ff.path) }], blockedBy: nil, engine: .ask),
                Case(
                    label: "process-scoped deny, that process", rules: [deny { $0.process = IdentityPattern(path: ff.path) }], process: ff, blockedBy: nil,
                    engine: .deny, divergence: .answerReachesEveryProgram),
                Case(label: "deny for another user", rules: [deny { $0.userID = 502 }], blockedBy: nil, engine: .ask),
                Case(label: "deny for this user", rules: [deny { $0.userID = 501 }], blockedBy: nil, engine: .deny, divergence: .answerReachesEveryProgram),
                Case(label: "outgoing deny", rules: [deny { $0.direction = .outgoing }], blockedBy: "d", engine: .deny),
                Case(label: "incoming deny", rules: [deny { $0.direction = .incoming }], blockedBy: nil, engine: .ask),
                Case(
                    label: "until-logout deny of this session", rules: [deny { $0.lifetime = Lifetime(.untilLogout, token: "session") }], blockedBy: "d",
                    engine: .deny),
                Case(
                    label: "until-logout deny of another session", rules: [deny { $0.lifetime = Lifetime(.untilLogout, token: "old") }], blockedBy: nil,
                    engine: .ask),
                Case(
                    label: "expired dated deny", rules: [deny { $0.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1)) }], blockedBy: nil,
                    engine: .ask),
                Case(label: "once deny", rules: [deny { $0.lifetime = Lifetime(.once) }], blockedBy: nil, engine: .deny, divergence: .onceNeverBlocks),
                Case(
                    label: "deny on port 443", rules: [deny { $0.ports = [PortRange(443)] }], blockedBy: nil, engine: .deny,
                    divergence: .denyNeedsFactsTheQueryLacks),
                Case(label: "TCP deny", rules: [deny { $0.transport = .tcp }], blockedBy: nil, engine: .deny, divergence: .denyNeedsFactsTheQueryLacks),
                Case(label: "deny of any destination", rules: [rule("any", .deny)], blockedBy: nil, engine: .deny, divergence: .denyNeedsFactsTheQueryLacks),
                // Profiles: the effective policy of the active profile.
                Case(label: "group on in profile Home", rules: [deny { $0.groupID = "mine" }], activeProfile: "home", blockedBy: "d", engine: .deny),
                Case(label: "group off in profile Work", rules: [deny { $0.groupID = "mine" }], activeProfile: "work", blockedBy: nil, engine: .ask),
                Case(label: "group with no profile active", rules: [deny { $0.groupID = "mine" }], blockedBy: "d", engine: .deny),
                Case(
                    label: "deny for profile Work while Work is active", rules: [deny { $0.profileID = "work" }], activeProfile: "work", blockedBy: nil,
                    engine: .deny, divergence: .denyNeedsFactsTheQueryLacks),
                Case(
                    label: "deny for profile Work while Home is active", rules: [deny { $0.profileID = "work" }], activeProfile: "home", blockedBy: nil,
                    engine: .ask),
                Case(
                    label: "Silent Allow profile, deny still blocks", rules: [deny()], profiles: [Profile(id: "home", name: "Home", mode: .silentAllow)],
                    activeProfile: "home", blockedBy: "d", engine: .deny)
            ]
        }()
    }
}
