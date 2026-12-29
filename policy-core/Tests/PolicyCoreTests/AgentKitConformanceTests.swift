import Foundation
import Testing
@testable import PolicyCore

/// The interchange kit's own cases (`Fixtures/agent-kit`), run through the real readers and both matchers: the policy file and its lists are
/// read, planned and applied to an empty configuration, and every host is asked in its profile at its time.
struct AgentKitConformanceTests {
    private struct Case: Decodable {
        var id: Int
        var profile: String
        var host: String?
        var at: Date
        var expectedRemainingLists: [String]
    }
    /// Where this app decides otherwise, and why. Everything else has to agree with the kit.
    private static let differences: [Int: [String]] = [
        // A plain name in a list covers the names below it, as in every blocklist people use. The kit reads it as that one name.
        3: ["privacy"],
        // Not host names, and never what DNS or a connection reports. They are below a blocked name, so they stay blocked.
        35: ["privacy"], 38: ["privacy"], 39: ["privacy"]
    ]

    private static func data(_ path: String) throws -> Data {
        try Data(contentsOf: #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("agent-kit/" + path))
    }
    private static func configuration() throws -> Configuration {
        let file = try PolicyFile(parsing: data("policy.example.json"))
        let empty = Configuration(policy: Policy(rules: [], mode: .silentAllow))
        return try PolicyFilePlan(file, lists: file.lists.map { try PolicyFileList($0, data: data($0.path)) }, current: empty).applied(to: empty)
    }

    @Test("the kit's 40 cases give the lists it expects, in the connection matcher and in the DNS matcher")
    func theCasesGiveTheExpectedLists() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let cases = try decoder.decode([Case].self, from: Self.data("fixtures/cases.json"))
        #expect(cases.count == 40)
        let configuration = try Self.configuration()
        for item in cases {
            let policy = try configuration.policy(forProfile: item.profile)
            // What a name looks like once a connection or a DNS message carried it.
            let name = item.host.map { HostnameNormalizer.aceName($0, trailingDot: .stripOne) ?? $0 }
            var byConnection: [String] = []
            var byDNS: [String] = []
            for list in ["hosts", "optional", "privacy"] {
                var only = policy
                only.rules.removeAll { $0.groupID != PolicyFilePlan.groupID(list) }
                var flow = PolicyEngineTests().flow("203.0.113.5")
                flow.verifiedHostnames = name.map { [$0] }
                flow.timestamp = item.at
                var engine = try PolicyEngine(policy: only)
                if engine.evaluate(flow).action == .deny { byConnection.append(list) }
                if let name, try DNSBlockMatcher(policy: only).decision(name: name, process: nil, now: item.at) != nil { byDNS.append(list) }
            }
            let expected = Self.differences[item.id] ?? item.expectedRemainingLists
            #expect(byConnection == expected, "case \(item.id), connection")
            #expect(byDNS == expected, "case \(item.id), DNS")
        }
    }

    /// `*.name` is the wildcard form many lists are written in, and it means what the plain name means. The kit has it as unsupported.
    @Test("of the kit's rejected lines only the wildcard form is read")
    func ofTheRejectedLinesOnlyTheWildcardFormIsRead() throws {
        let parsed = try BlocklistParser.parse(Self.data("fixtures/reject.txt"))
        #expect(parsed.domains == ["wildcard.example.test"])
        var text = String(decoding: try Self.data("fixtures/reject.txt"), as: UTF8.self)
        text = text.replacingOccurrences(of: "*.wildcard.example.test\n", with: "")
        let source = PolicyFile.List(id: "rejected", path: "reject.txt", format: .domains)
        #expect(throws: PolicyFileError.self, "a file without one usable name never replaces a list") { try PolicyFileList(source, data: Data(text.utf8)) }
    }
}
