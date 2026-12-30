import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Synchronization
import Testing
@testable import AgentClient

/// How a client gets the rules with the lists it wants: first without them, then page by page, from old services as well.
struct AgentClientBlocklistsTests {
    /// The configuration calls of a service, with `pageSize` entries in a page.
    private final class Service: Sendable {
        struct State {
            var configuration: Configuration
            var revision: UInt64 = 5
            var calls: [String] = []
            /// Changes the rules after so many pages.
            var movesAfter: Int?
            var hasPages = true
            var fullReply: Data?
        }
        let state: Mutex<State>
        let pageSize: Int
        init(_ configuration: Configuration, pageSize: Int) {
            state = Mutex(State(configuration: configuration))
            self.pageSize = pageSize
        }
        func answer(_ call: String, _ payload: Data?) -> (Data?, String?)? {
            state.withLock { state in
                state.calls.append(call == "configuration" ? (payload == Data([1]) ? "everything" : "rules") : call)
                do {
                    switch call {
                    case "configuration": return (try reply(state, everything: payload == Data([1])), nil)
                    case "blocklistEntries":
                        guard state.hasPages else { return (nil, "unavailable") }
                        let request = try WireCoding.decoder.decode(BlocklistEntriesRequest.self, from: payload ?? Data())
                        if let left = state.movesAfter {
                            state.movesAfter = left == 0 ? nil : left - 1
                            if left == 0 {
                                state.revision += 1
                                state.configuration.policy.rules.removeAll { $0.id == "last" }
                            }
                        }
                        guard request.revision == state.revision else { return (nil, "revision-conflict:\(state.revision)") }
                        let runs = state.configuration.policy.rules.runs(inGroup: request.groupID, skipping: request.start, limit: pageSize)
                        return (try WireCoding.compactEncoder.encode(BlocklistEntriesPage(runs: runs)), nil)
                    default: return nil
                    }
                } catch { return (nil, "invalid:\(error)") }
            }
        }
        private func reply(_ state: State, everything: Bool) throws -> Data {
            if everything, let full = state.fullReply { return full }
            var shown = state.configuration
            let lists = Set((shown.policy.groups ?? []).filter(\.isBlocklist).map(\.id))
            let omitted = everything ? [:] : shown.policy.rules.countsByGroup.filter { lists.contains($0.key) }
            if !everything { shown.policy.rules = shown.policy.rules.rules(outside: lists) }
            return try WireCoding.encoder.encode(
                ConfigurationSnapshot(
                    revision: state.revision, settingsRevision: 0, configuration: shown, effectiveMode: .interactive, omittedRuleCounts: omitted))
        }
        var calls: [String] { state.withLock { $0.calls } }
    }

    private static func own(_ id: String) -> Rule { Rule(id: id, action: .allow, destination: Destination(.host, "\(id).example")) }
    private static let rules = RuleList(
        [own("first")] + BlocklistParser.rules(for: (0..<900).map { "a\($0).example" }, groupID: "long") + [own("middle")]
            + BlocklistParser.rules(for: ["mine.example"], groupID: "mine") + [own("last")])
    private static let configuration = Configuration(
        policy: Policy(rules: rules, groups: [RuleGroup(id: "long", isBlocklist: true), RuleGroup(id: "mine", isBlocklist: true)]))

    private func with(_ service: Service, _ body: (AgentClient) async throws -> Void) async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let endpoint = HoldingEndpoint()
        endpoint.answers = { service.answer($0, $1) }
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        try await body(client)
    }

    @Test("all lists come in pages after the rules, and every rule is where the service has it")
    func allListsComeInPages() async throws {
        let service = Service(Self.configuration, pageSize: 400)
        try await with(service) { client in
            let snapshot = try await client.configuration(with: .all)
            #expect(snapshot.configuration.policy.rules == Self.rules)
            #expect(snapshot.omittedRuleCounts.isEmpty)
        }
        #expect(service.calls == ["rules"] + Array(repeating: "blocklistEntries", count: 4))
    }

    @Test("a list that is too long for the choice stays a number")
    func aLongListStaysANumber() async throws {
        let service = Service(Self.configuration, pageSize: 400)
        try await with(service) { client in
            let some = try await client.configuration(with: .upTo(10))
            #expect(some.omittedRuleCounts == ["long": 900])
            #expect(some.configuration.policy.rules.map(\.id) == ["first", "middle", "last"] + Self.rules.rules(inGroup: "mine").map(\.id))
            let none = try await client.configuration(with: .upTo(0))
            #expect(none.omittedRuleCounts == ["long": 900, "mine": 1])
        }
        #expect(service.calls == ["rules", "blocklistEntries", "rules"])
    }

    @Test("when the rules change between two pages it starts again")
    func aChangeInBetweenStartsAgain() async throws {
        let service = Service(Self.configuration, pageSize: 400)
        service.state.withLock { $0.movesAfter = 1 }
        try await with(service) { client in
            let snapshot = try await client.configuration(with: .all)
            #expect(snapshot.revision == 6)
            #expect(snapshot.configuration.policy.rules.map(\.id) == Self.rules.map(\.id).filter { $0 != "last" })
        }
    }

    @Test("a service without pages is asked for everything, and only a reply that is too large leaves the lists out")
    func anOldServiceIsAskedForEverything() async throws {
        let service = Service(Self.configuration, pageSize: 400)
        service.state.withLock { $0.hasPages = false }
        try await with(service) { client in
            let all = try await client.configuration(with: .all)
            #expect(all.configuration.policy.rules == Self.rules)
            service.state.withLock { $0.fullReply = Data(repeating: 0x20, count: 8 * 1024 * 1024 + 1) }
            await #expect(throws: AgentClientError.oversizedReply) { try await client.configuration(with: .all) }
            let some = try await client.configuration(with: .upTo(10))
            #expect(some.omittedRuleCounts == ["long": 900, "mine": 1])
        }
    }

    @Test("a service that sends an empty page does not keep the client asking")
    func anEmptyPageEndsIt() async throws {
        let service = Service(Self.configuration, pageSize: 0)
        try await with(service) { client in
            await #expect(throws: AgentClientError.malformedReply) { try await client.configuration(with: .all) }
        }
        #expect(service.calls.count == 2)
    }
}
