import Foundation
import Testing
@testable import PolicyCore

/// Addresses in `.lsrules` blocklists that take a large part of an address space.
extension LSRulesImporterTests {
    @Test("a blocklist file with an entry over the address limit is refused at that entry", arguments: ["0.0.0.0/0", "::/0", "::ffff:0:0/96", "128.0.0.0/1"])
    func blocklistFileWithATooWideEntryIsRefused(entry: String) {
        let text = #"{"name": "t", "denied-remote-addresses": ["\#(entry)"]}"#
        let issues = LSRulesFixture.issues(text, LSRulesFixture.options(blocklist: true))
        #expect(issues.map(\.path) == ["denied-remote-addresses[0]"])
        #expect(issues.first?.message.contains("too much of the address space") == true)
        #expect(LSRulesFixture.issues(text).isEmpty, "an ordinary group is someone's own rules and may hold any range")
    }

    /// It was taken for "any": one line in an online rule group could deny everything, or allow it.
    @Test("a range that cannot be stored is refused and does not become any address")
    func aRangeThatCannotBeStoredIsRefused() {
        let text = #"{"name": "t", "rules": [{"action": "deny", "process": "any", "remote-addresses": "::/80"}]}"#
        #expect(LSRulesFixture.issues(text).contains { $0.path == "rules[0].remote-addresses" })
        let storable = text.replacingOccurrences(of: "::/80", with: "2001:db8::/80")
        #expect(LSRulesFixture.issues(storable).isEmpty)
    }
}
