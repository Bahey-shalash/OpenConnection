import Foundation
import Testing
@testable import PolicyCore

/// Builders for the rows of `private research notes` that `PolicyEngineTests` pins. Each test names the row it covers.
extension PolicyEngineTests {
    func rowFlow(_ ip: String = "203.0.113.5", names: [String]? = ["api.example.com"], id: String = "f1") -> Flow {
        Flow(
            id: id,
            process: ProcessIdentity(
                path: "/Applications/Example.app/Contents/MacOS/Example", codeIdentifier: "org.example.app", teamIdentifier: "TEAM123456",
                signatureTrusted: true, instanceID: "pid-start"),
            userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: ip, remotePort: 443, verifiedHostnames: names,
            timestamp: Date(timeIntervalSince1970: 100))
    }
    func hostRule(_ id: String, _ action: Action, _ name: String) -> Rule { Rule(id: id, action: action, destination: Destination(.host, name)) }
    func makeEngine(
        _ rules: [Rule], groups: [RuleGroup] = [], mode: OperationMode = .interactive, filterEnabled: Bool? = nil, local: [String]? = nil,
        broadcast: [String]? = nil, options: PolicyEngine.Options = .init()
    ) throws -> PolicyEngine {
        try PolicyEngine(
            policy: Policy(rules: rules, groups: groups, mode: mode, filterEnabled: filterEnabled, localNetworkAddresses: local, broadcastAddresses: broadcast),
            options: options)
    }

    func trustedAllow(_ id: String, priority: Int = 1) -> Rule {
        var rule = Rule(id: id, action: .allow, priority: priority)
        rule.process = IdentityPattern(path: "/Applications/Example.app/Contents/MacOS/Example", requireTrustedSignature: true)
        return rule
    }

    func blocklistGroup(_ entries: [(String, DestinationKind, String)], group: RuleGroup) -> ([Rule], [RuleGroup]) {
        let rules = entries.map { entry -> Rule in
            var r = Rule(id: entry.0, action: .deny, destination: Destination(entry.1, entry.2))
            r.groupID = group.id
            return r
        }
        return (rules, [group])
    }
}
