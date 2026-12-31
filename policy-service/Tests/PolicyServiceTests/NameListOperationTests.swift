import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// `replaceNameList`: a whole list as one operation, without losing what the user switched off, and never an empty one.
struct NameListOperationTests {
    private let list = RuleGroup(id: "l", isBlocklist: true, name: "List")
    private func apply(_ operation: ConfigurationOperation, to configuration: Configuration) throws -> Configuration {
        try ConfigurationEdits.applying([operation], to: configuration, active: nil).configuration
    }

    @Test("the names become the group's entries and a switched-off entry stays off")
    func theNamesBecomeTheEntries() throws {
        var own = Rule(id: "own", action: .allow, destination: Destination(.domain, "a.example"))
        own.notes = "kept"
        var current = try apply(.replaceNameList(group: list, names: ["a.example", "b.example"]), to: Configuration(policy: Policy(rules: [own])))
        let off = try #require(current.policy.rules.firstIndex { $0.groupID == "l" && $0.destination?.value == "b.example" })
        current.policy.rules[off].enabled = false
        let next = try apply(.replaceNameList(group: list, names: ["b.example", "c.example"]), to: current)
        try next.validate()
        let entries = next.policy.rules.filter { $0.groupID == "l" }
        #expect(entries.map(\.destination?.value) == ["b.example", "c.example"])
        #expect(entries.map { $0.enabled ?? true } == [false, true])
        #expect(entries.first?.id == current.policy.rules[off].id, "the same name keeps its ID")
        #expect(next.policy.rules.first?.notes == "kept")
    }

    @Test("a name every owner's sites lie under is refused, with the name")
    func aPublicSuffixIsRefused() {
        let error = #expect(throws: ServiceError.self) {
            try apply(.replaceNameList(group: list, names: ["a.example", "co.uk"]), to: Configuration(policy: Policy(rules: [])))
        }
        #expect(error.map { "\($0)" }?.contains("co.uk") == true)
    }

    @Test("a public suffix is refused however it is written", arguments: ["CO.UK", "co.uk.", "Com", "公司.cn", "xn--55qx5d.cn"])
    func aPublicSuffixIsRefusedHoweverItIsWritten(name: String) {
        #expect(throws: (any Error).self) {
            let next = try apply(.replaceNameList(group: list, names: ["a.example", name]), to: Configuration(policy: Policy(rules: [])))
            try next.validate()
        }
    }

    @Test("an empty list and a group that is no blocklist are refused")
    func anEmptyListIsRefused() {
        let current = Configuration(policy: Policy(rules: []))
        #expect(throws: ServiceError.self) { try apply(.replaceNameList(group: list, names: []), to: current) }
        #expect(throws: ServiceError.self) { try apply(.replaceNameList(group: RuleGroup(id: "g"), names: ["a.example"]), to: current) }
    }
}
