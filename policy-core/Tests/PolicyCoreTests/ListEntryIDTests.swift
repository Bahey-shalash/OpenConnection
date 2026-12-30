import CryptoKit
import Foundation
import Testing
@testable import PolicyCore

/// The ID of a list entry as a number. History, counters and exceptions name entries by its text, so the text can never change.
struct ListEntryIDTests {
    /// The text as it was made before there was a number.
    private func reference(_ groupID: String, _ kind: RuleIdentity.ListEntryKind, _ value: String) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
        let digest = SHA256.hash(data: Data("\(groupID)\0\(kind.rawValue)\0\(value)".utf8))
        var bits = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var text = Array("b-".utf8)
        for index in 0..<13 {
            if index == 10 { bits = digest.dropFirst(8).prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } << 32 }
            text.append(alphabet[Int(bits >> 58)])
            bits <<= 6
        }
        return String(decoding: text, as: UTF8.self)
    }

    @Test("an entry keeps the ID it always had")
    func anEntryKeepsItsID() {
        for number in 0..<5_000 {
            let kind: RuleIdentity.ListEntryKind = number % 3 == 0 ? .address : .domain
            let id = RuleIdentity.listEntry(groupID: "list-\(number % 7)", kind: kind, value: "name\(number).example")
            #expect(id == reference("list-\(number % 7)", kind, "name\(number).example"))
            #expect(ListEntryID(id.utf8)?.text == id)
        }
    }

    @Test(
        "text that is not exactly such an ID is not read as one",
        arguments: ["", "b-", "b-AAAAAAAAAAAA", "b-AAAAAAAAAAAAAA", "c-AAAAAAAAAAAAA", "b-AAAAAAAAAAAA="])
    func otherTextIsNoSuchID(text: String) { #expect(ListEntryID(text.utf8) == nil) }
}
