import Foundation
import PolicyCore
import SharedTestSupport
import Testing

@testable import SubscriptionUpdater

/// A list comes from a server nobody here controls. However damaged it is, it is refused or read, it never crashes the reader, and a list
/// that blocks can only block, one place at a time.
extension SubscriptionUpdaterTests {
    private static let addresses = Data(
        "# list\n203.0.113.7\n198.51.100.0/24\n192.0.2.10 - 192.0.2.20\n2001:db8::1\n2001:db8:abcd::/48\n2001:db8::10-2001:db8::20 ; x\n0.0.0.0/0\n".utf8)
    private static let names = Data(
        (#"{"name":"List","description":"d","denied-remote-domains":["ads.example","co.uk"],"denied-remote-hosts":["a.example"],"#
            + #""denied-remote-addresses":["203.0.113.7","198.51.100.0/24"],"rules":[{"action":"deny","process":"any","remote-domains":["b.example"]}]}"#).utf8)
    private static let rules = Data(
        (#"{"name":"Group","description":"d","rules":["#
            + #"{"action":"allow","process":"/usr/bin/curl","remote-domains":["b.example"],"ports":"443","protocol":"tcp","notes":"n"},"#
            + #"{"action":"deny","process":"any","remote-hosts":["c.example"],"disabled":true}]}"#).utf8)

    @Test("damaged address lists never crash the reader, and every entry it takes reads back as itself")
    func damagedAddressLists() throws {
        var read = 0
        DamagedInput.forEach([Self.addresses], rounds: 4_000) { data, _ in
            guard let result = try? AddressListParser.parse(data) else { return }
            if !result.entries.isEmpty { read += 1 }
            for entry in result.entries {
                let again = AddressListParser.classify(entry.text)
                if again != .entry(entry) { Issue.record("\(entry.text) reads back as \(again)") }
            }
        }
        #expect(read > 1_000)
    }

    @Test("damaged lists of every kind leave rules that load, and one that blocks never allows or blocks everything")
    func damagedDownloads() async throws {
        let samples = [
            Self.addresses, Self.names, Data("0.0.0.0 ads.example tracker.example\n127.0.0.1 localhost\n".utf8),
            Data("[Adblock Plus 2.0]\n||ads.example^$third-party\n@@||good.example^\nexample.com##.x\n".utf8)
        ]
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        let groups = [RuleGroup(id: "b", isBlocklist: true, name: "B"), RuleGroup(id: "r", isBlocklist: false, name: "R")]
        try await updater.add(SubscriptionConfig(id: "b", url: "https://lists.example.com/b", kind: .blocklist, groupID: "b", updateInterval: 3600))
        try await updater.add(SubscriptionConfig(id: "r", url: "https://lists.example.com/r", kind: .ruleGroup, groupID: "r", updateInterval: 3600))
        var updated: [String: Int] = [:]
        for (round, var input) in DamagedInput.inputs(1_200).enumerated() {
            let id = round % 3 == 0 ? "r" : "b"
            let body =
                round % 3 == 0 ? input.message(from: Self.rules) : round % 3 == 1 ? input.message(from: Self.names) : input.make(from: samples, garbage: false)
            net.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: body) }
            let result = try await updater.update(id: id, policy: Policy(rules: [], groups: groups), force: true)
            guard case .updated = result.outcome else { continue }
            updated[id, default: 0] += 1
            #expect(throws: Never.self, "round \(round)") { _ = try PolicyEngine(policy: result.policy) }
            guard id == "b" else { continue }
            for rule in result.policy.rules where rule.action != .deny || rule.destination.map({ [.any, .localNetwork].contains($0.kind) }) ?? true {
                Issue.record("round \(round): a blocklist brought \(rule)")
            }
        }
        #expect((updated["b"] ?? 0) > 80 && (updated["r"] ?? 0) > 20, "\(updated)")
    }
}
