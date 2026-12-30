import Foundation
import PolicyCore
import Testing
@testable import PolicyWire

/// The messages that carry long blocklists: small enough to send, and the short changes as they always were.
struct BlocklistWireTests {
    private static func configuration(_ count: Int) -> Configuration {
        let rules = BlocklistParser.rules(for: (0..<count).map { "tracker-\($0).advertising.example" }, groupID: "ads")
        return Configuration(policy: Policy(rules: rules, groups: [RuleGroup(id: "ads", isBlocklist: true)]))
    }

    @Test("a configuration with 150,000 names is one request the service takes")
    func aLongConfigurationFitsOneRequest() throws {
        let configuration = Self.configuration(150_000)
        let payload = try ConfigurationChange(expectedRevision: 3, operations: [.replaceConfiguration(configuration)]).payload()
        #expect(payload.count < ConfigurationWire.maximumRequestBytes, "\(payload.count) bytes")
        let read = try WireCoding.decoder.decode(ConfigurationChange.self, from: payload)
        guard case .replaceConfiguration(let same)? = read.operations.first else {
            Issue.record("not a replacement")
            return
        }
        #expect(same.policy.rules == configuration.policy.rules)
    }

    @Test("a short configuration is sent as every version reads it")
    func aShortConfigurationIsSentInFull() throws {
        let change = ConfigurationChange(expectedRevision: 3, operations: [.replaceConfiguration(Self.configuration(1_500))])
        #expect(try change.payload() == WireCoding.encoder.encode(change))
        #expect(!String(decoding: try change.payload(), as: UTF8.self).contains("entries"))
    }

    @Test("a page is written compactly and read back")
    func pagesAreWrittenCompactly() throws {
        let rules = Self.configuration(5_000).policy.rules
        let page = BlocklistEntriesPage(runs: rules.runs(inGroup: "ads"))
        let data = try WireCoding.compactEncoder.encode(page)
        #expect(data.count < 5_000 * 40, "\(data.count) bytes")
        let read = try WireCoding.decoder.decode(BlocklistEntriesPage.self, from: data)
        #expect(read.count == 5_000)
        #expect(read.runs.first?.rules == rules)
    }

    @Test("a choice takes the lists up to its length")
    func aChoiceTakesTheListsUpToItsLength() {
        #expect(BlocklistChoice.all.takes(.max))
        #expect(BlocklistChoice.upTo(10).takes(10) && !BlocklistChoice.upTo(10).takes(11))
        #expect(!BlocklistChoice.upTo(0).takes(1))
    }
}
