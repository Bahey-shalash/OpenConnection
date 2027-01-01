import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionCLI

/// Two rules that differ only in what limits them must not read the same in `rule list`.
struct RuleListColumnsTests {
    @Test("the table says what limits a rule")
    func theTableSaysWhatLimitsARule() async throws {
        var incoming = Rule(id: "a1", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        incoming.direction = .incoming
        incoming.transport = .udp
        var profiled = Rule(id: "a2", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        profiled.profileID = "cafe"
        profiled.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_800_003_600))
        var ended = Rule(id: "a3", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        ended.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_799_999_000))
        var helped = Rule(id: "a4", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        helped.process = IdentityPattern(codeIdentifier: "com.example.tool", teamIdentifier: "ABCDE12345")
        helped.helper = IdentityPattern(path: "/usr/bin/curl")
        helped.lifetime = Lifetime(.untilRestart)
        let service = FakeService(configuration: sampleConfiguration())
        service.configuration.policy.rules.append(contentsOf: [incoming, profiled, ended, helped])
        let lines = await invoke(["rule", "list"], service: service).out.split(separator: "\n")
        func row(_ id: String) throws -> String { String(try #require(lines.first { $0.hasPrefix(id) })) }
        #expect(try row("a1").contains("incoming, udp"))
        #expect(try row("a2").contains("in Cafe, until 2027-01-15 09:00:00"))
        #expect(try row("a3").contains("ended 2027-01-15"))
        #expect(try row("a4").contains("via /usr/bin/curl, until restart"))
        #expect(try row("a4").hasSuffix("com.example.tool"), "a program named by its signature is not every program")
        #expect(try row("r3").contains(" - "), "a rule without limits says so")
    }
}
