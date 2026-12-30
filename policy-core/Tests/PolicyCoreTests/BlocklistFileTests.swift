import CryptoKit
import Foundation
import Testing
@testable import PolicyCore

/// The lines a large blocklist is stored as. The bytes are a format on disk: a later build has to read them.
struct BlocklistFileTests {
    private func entry(_ id: String, _ kind: DestinationKind, _ value: String, enabled: Bool? = nil) -> Rule {
        var rule = Rule(id: id, action: .deny, destination: Destination(kind, value))
        rule.groupID = "list"
        rule.enabled = enabled
        return rule
    }

    @Test("an entry is one short line, and the line reads back as the same rule")
    func anEntryIsOneShortLine() throws {
        let rules = [
            entry("a", .domain, "ads.example"), entry("b", .host, "one.example", enabled: true), entry("c", .ip, "192.0.2.1", enabled: false),
            entry("d", .cidr, "2001:db8::/32")
        ]
        let data = try BlocklistFile.encode(RuleList(rules))
        #expect(String(decoding: data, as: UTF8.self) == "=a\tdads.example\n+b\thone.example\n-c\ti192.0.2.1\n=d\tc2001:db8::/32\n")
        #expect(try GoldenJSON.data(BlocklistFile.decode(data, groupID: "list")) == GoldenJSON.data(rules))
    }

    /// The golden rules set every property of `Rule` at least once, so a property the short line would drop shows up here.
    @Test("a rule that says more than an entry is kept whole")
    func aRuleThatSaysMoreIsKeptWhole() throws {
        var rules = GoldenConfiguration.make().policy.rules.map { rule in
            var rule = rule
            rule.groupID = "list"
            return rule
        }
        var several = Destination(.ip)
        several.values = ["192.0.2.1", "192.0.2.2"]
        rules.append(entry("many", .ip, ""))
        rules[rules.count - 1].destination = several
        rules.append(entry("tab\tin id", .domain, "ads.example"))
        rules.append(entry("line", .domain, "ads\n.example"))
        var unranked = entry("no priority", .domain, "ads.example")
        unranked.priority = nil
        rules.append(unranked)
        let data = try BlocklistFile.encode(RuleList(rules))
        #expect(try GoldenJSON.data(BlocklistFile.decode(data, groupID: "list")) == GoldenJSON.data(rules))
    }

    /// `Entry.init` reads the inline properties by hand and refuses a rule with details. A new inline one must be added there, or a list
    /// would lose it on disk.
    @Test("the short line accounts for every property of a rule")
    func theShortLineAccountsForEveryProperty() {
        #expect(Mirror(reflecting: Rule(id: "a", action: .deny)).children.count == 7)
        #expect(Mirror(reflecting: Destination(.domain, "a")).children.count == 3)
    }

    @Test("a line that is not an entry is refused", arguments: ["?a\tdads.example", "=a", "=a\t", "=a\txads.example", "{not json"])
    func aLineThatIsNotAnEntryIsRefused(line: String) {
        #expect(throws: (any Error).self) { try BlocklistFile.decode(Data((line + "\n").utf8), groupID: "list") }
    }

    @Test("a sealed list opens only under its key and key identifier")
    func aSealedListOpensOnlyUnderItsKey() throws {
        let key = SymmetricKey(size: .bits256)
        let sealed = try BlocklistFile.seal(Data("list".utf8), keyIdentifier: "one", key: key)
        #expect(try BlocklistFile.open(sealed, keyIdentifier: "one", key: key) == Data("list".utf8))
        #expect(throws: (any Error).self) { try BlocklistFile.open(sealed, keyIdentifier: "two", key: key) }
        #expect(throws: (any Error).self) { try BlocklistFile.open(sealed, keyIdentifier: "one", key: SymmetricKey(size: .bits256)) }
    }
}
