import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionCLI

/// A block of a developer's program is two rules, and the command line writes, shows, switches and removes them as one.
@Suite struct RulePairCommandTests {
    @Test("a block is written as two rules, listed once, and switched and removed together")
    func asOne() async throws {
        let service = FakeService(configuration: sampleConfiguration())
        #expect(await invoke(["rule", "add", "deny", "203.0.113.9", "--app", "/Applications/Example.app"], service: service).status == 0)
        func pair() -> [Rule] { service.configuration.policy.rules.filter { $0.destination?.value == "203.0.113.9" } }
        let added = pair()
        try #require(added.count == 2)
        let first = try #require(added.first { !$0.id.hasSuffix(".second") })
        #expect(added.contains { $0.id == first.id + ".second" && $0.process?.path == nil })
        let listed = await invoke(["rule", "list"], service: service)
        #expect(listed.out.contains(first.id) && !listed.out.contains(".second"), "\(listed.out)")
        let disabled = await invoke(["rule", "disable", first.id], service: service)
        #expect(disabled.out.contains("Disabled 1 rule.") && pair().allSatisfy { $0.enabled == false }, "\(disabled.out)\(disabled.err)")
        #expect(await invoke(["rule", "remove", first.id + ".second"], service: service).status == 0)
        #expect(pair().isEmpty)
    }

    @Test("asking for a rule's connections takes those of its second rule too")
    func bothAreAsked() async throws {
        let rules = FakeService(configuration: sampleConfiguration())
        #expect(await invoke(["rule", "add", "deny", "203.0.113.9", "--app", "/Applications/Example.app"], service: rules).status == 0)
        let first = try #require(rules.configuration.policy.rules.first { $0.destination?.value == "203.0.113.9" && !$0.id.hasSuffix(".second") })
        let asked = try ArgumentParser.parse(["--rule", first.id], options: LogCommands.filterOptions, positionals: [])
        var filters = try LogCommands.Filters(asked)
        try await filters.findPartner(rules)
        #expect(filters.askedRule == nil && filters.wants(first.id) && filters.wants(first.id + ".second") && !filters.wants("other"))
    }
}
