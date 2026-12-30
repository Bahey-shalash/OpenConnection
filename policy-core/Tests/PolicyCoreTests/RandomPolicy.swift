import Foundation
@testable import PolicyCore

/// Policies and questions made by chance from a seed, so that a failure can be repeated. Names and addresses come from small pools: most
/// questions meet several rules, and the same name stands in several lists, as a host and as a domain, switched on and off.
struct RandomPolicy {
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return mixed ^ (mixed >> 31)
        }
    }
    static let now = Date(timeIntervalSince1970: 1_000_000)
    static let profiles = ["home", "work"]
    private static let users: [UInt32] = [501, 502]
    private static let programs = ["/usr/bin/curl", "/Applications/Browser.app/Contents/MacOS/Browser"]
    private static let labels = ["a", "b", "ads", "www", "x1", "_dmarc", "cdn-3", "xn--bcher-kva", "t"]
    private static let tops = ["example", "test", "co.uk", "net"]
    private static let oddNames = [
        "Ads.Example", "bücher.example", "ads.example.", "example", "net", "uk", "ads。example", "straße.test", String(repeating: "a", count: 63) + ".test",
        "a.b.a.b.a.b.net"
    ]
    private static let addressParts = ["0", "1", "9", "77", "128", "255"]

    private var random: Generator
    init(seed: UInt64) { random = Generator(state: seed) }

    mutating func pick<Value>(_ values: [Value]) -> Value { values[Int.random(in: 0..<values.count, using: &random)] }
    mutating func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &random) == 0 }

    mutating func name(odd: Bool = true) -> String {
        if odd, chance(25) { return pick(Self.oddNames) }
        let depth = Int.random(in: 0...3, using: &random)
        return ((0..<depth).map { _ in pick(Self.labels) } + [pick(Self.tops)]).joined(separator: ".")
    }
    mutating func address() -> String {
        switch Int.random(in: 0..<10, using: &random) {
        case 0: "2001:db8:\(pick(["0", "1", "ffff"]))::\(pick(["1", "5", "ff"]))"
        case 1: "::ffff:10.\(pick(Self.addressParts)).0.\(pick(Self.addressParts))"
        default: "10.\(pick(Self.addressParts)).\(pick(Self.addressParts)).\(pick(Self.addressParts))"
        }
    }
    private mutating func network() -> String {
        let base = address()
        // An IPv4 address written as IPv6 has no shorter prefix than that form's own.
        if base.hasPrefix("::ffff:") { return "\(base)/\(pick([96, 104, 120, 128]))" }
        return base.contains(":") ? "\(base)/\(pick([0, 32, 33, 48, 96, 112, 127, 128]))" : "\(base)/\(pick([0, 7, 8, 9, 16, 23, 24, 25, 31, 32]))"
    }

    private mutating func entry(_ id: String, group: String, odd: Bool = true) -> Rule {
        let destination: Destination =
            switch Int.random(in: 0..<10, using: &random) {
            case 0: Destination(.ip, address())
            case 1: Destination(.cidr, network())
            case 2, 3: Destination(.host, name(odd: odd))
            default: Destination(.domain, name(odd: odd))
            }
        var rule = Rule(id: id, action: .deny, destination: destination)
        rule.groupID = group
        rule.enabled = pick([nil, nil, nil, true, false])
        return rule
    }
    /// A rule of the user's own, which may outrank a list, lose to it or tie with another.
    private mutating func ownRule(_ id: String) -> Rule {
        var rule = entry(id, group: "mine")
        rule.action = pick([.allow, .allow, .deny, .ask])
        rule.groupID = pick([nil, "mine"])
        rule.priority = pick([0, 0, 1, 2])
        if chance(6) { rule.destination = Destination(pick([.any, .localNetwork])) }
        if chance(8) {
            rule.destination = Destination(.domain)
            rule.destination?.values = [name(), name()]
        }
        if chance(4) { rule.process = IdentityPattern(path: pick(Self.programs)) }
        if chance(8) { rule.userID = pick(Self.users) }
        if chance(6) { rule.profileID = pick(Self.profiles) }
        if chance(10) { rule.transport = .udp }
        if chance(10) { rule.lifetime = Lifetime(.untilDate, deadline: Self.now.addingTimeInterval(pick([-1, 0, 1]))) }
        if chance(10) { rule.notify = true }
        if chance(25) { rule.presentation = .hideFromMonitor }
        return rule
    }
    private mutating func blocklist(_ id: String, _ rules: [Rule]) -> RuleGroup {
        var group = RuleGroup(id: id, enabled: !chance(6), isBlocklist: true)
        let entries = rules.compactMap(\.destination)
        func values(_ kinds: Set<DestinationKind>) -> [String] { entries.filter { kinds.contains($0.kind) }.compactMap(\.value) }
        if chance(2) { group.disabledDomains = (0..<5).map { _ in pick(values([.domain])) } }
        if chance(2) { group.disabledHosts = (0..<5).map { _ in pick(values([.host])) } }
        if chance(2) { group.disabledIPRanges = [pick(values([.ip])), pick(values([.cidr])), "10.9.0.0-10.9.0.200"] }
        if chance(4) { group.disabledInProfiles = [pick(Self.profiles)] }
        if !chance(3) {
            group.exceptions = (0..<4).map { number in
                ListException(
                    id: "\(number)", name: name(), includesSubdomains: pick([nil, true]), profiles: pick([nil, nil, [pick(Self.profiles)]]),
                    expiresAt: pick([nil, Self.now, Self.now.addingTimeInterval(1)]))
            }
        }
        return group
    }

    /// Three blocklists, an ordinary group with a long run of plain denies, and rules of the user's own before, between and behind them.
    mutating func configuration() -> Configuration {
        var rules: [Rule] = []
        var groups = [RuleGroup(id: "mine", enabled: !chance(8)), RuleGroup(id: "denies")]
        for list in ["ads", "trackers", "more", "denies"] {
            rules += (0..<8).map { ownRule("own-\(list)-\($0)") }
            // The names that are written in another way stand first: they are kept as rules, and the run behind them is packed.
            let entries = (0..<Int.random(in: 280...320, using: &random)).map { entry("\(list)-\($0)", group: list, odd: $0 < 20) }
            rules += entries
            if list != "denies" { groups.append(blocklist(list, entries)) }
        }
        let profiles = Self.profiles.map { Profile(id: $0, name: $0) }
        let mode = pick([OperationMode.interactive, .silentAllow, .silentDeny])
        return Configuration(policy: Policy(rules: rules, groups: groups, mode: mode), profiles: profiles)
    }

    mutating func flow(_ id: String) -> Flow {
        let process = ProcessIdentity(path: pick(Self.programs))
        var flow = Flow(
            id: id, process: process, userID: pick(Self.users), direction: chance(12) ? .incoming : .outgoing, transport: pick([.tcp, .udp]),
            remoteAddress: address(), remotePort: 443, timestamp: Self.now)
        switch Int.random(in: 0..<6, using: &random) {
        case 0: break
        case 1: flow.verifiedHostnames = [name(), name()]
        case 2: flow.assertedHostname = name()
        case 3: flow.suspectedHostnames = [name(), name()]
        default: flow.connectName = name()
        }
        return flow
    }
    mutating func question() -> (name: String, aliases: [String]?, process: ProcessIdentity?, userID: UInt32?) {
        (name(), chance(4) ? [name(), name()] : nil, chance(3) ? nil : ProcessIdentity(path: pick(Self.programs)), chance(3) ? nil : pick(Self.users))
    }
}
