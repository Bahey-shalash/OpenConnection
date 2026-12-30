import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import PolicyService

/// The `explain` call over the real pinned agent interface: it has to say what the service enforces, and leave no trace.
@Suite(.tags(.integration))
struct ExplainIntegrationTests {
    private func harness(_ extra: [Rule] = [], mode: OperationMode = .silentAllow) async throws -> ServiceHarness {
        var entry = Rule(id: "entry", action: .deny, destination: Destination(.domain, "ads.example"))
        entry.groupID = "ads"
        var list = RuleGroup(id: "ads", isBlocklist: true, name: "Ads")
        list.exceptions = [ListException(id: "ok", name: "ok.ads.example")]
        return try await ServiceHarness.make(
            rules: [entry] + extra, groups: [list], profiles: [Profile(id: "p", name: "P", mode: mode)], writers: [], activeProfileID: "p")
    }
    func explain(_ request: ExplainRequest, _ h: ServiceHarness, _ connection: NSXPCConnection) async throws -> ExplainReply {
        let payload = try WireCoding.encoder.encode(request)
        return try await h.agentDecode(ExplainReply.self, connection) { $0.explain?(payload: payload, withReply: $1) }
    }

    @Test("a reader is told which list blocks a name, what would without it, and which exception holds")
    func aReaderIsToldWhichListBlocks() async throws {
        let h = try await harness()
        let agent = h.connectAgent()
        let blocked = try await explain(ExplainRequest(host: "x.ads.example"), h, agent)
        #expect(blocked.lookup?.blockedBy?.groupName == "Ads")
        #expect(blocked.lookup?.otherwiseBlockedBy == nil)
        #expect(blocked.connection.action == .deny)
        #expect(blocked.connection.rule?.destination == "ads.example")
        #expect(blocked.connectionOtherwise?.action == .allow)
        #expect(blocked.activeProfileID == "p")
        #expect(blocked.mode == .silentAllow)
        #expect(!blocked.addressRulesChecked)
        let excepted = try await explain(ExplainRequest(host: "ok.ads.example"), h, agent)
        #expect(excepted.lookup?.blockedBy == nil)
        #expect(excepted.connection.action == .allow)
        #expect(excepted.connectionOtherwise == nil, "no rule decided")
        #expect(excepted.exceptions.map(\.exception.id) == ["ok"])
        await h.shutdown()
    }

    @Test("explaining a connection that would be asked about asks nobody")
    func explainingAsksNobody() async throws {
        let h = try await harness(mode: .interactive)
        let agent = h.connectAgent()
        let reply = try await explain(ExplainRequest(host: "new.example", address: "198.51.100.7"), h, agent)
        #expect(reply.connection.action == .ask)
        #expect(reply.addressRulesChecked)
        #expect(try await h.prompts(agent).isEmpty)
        #expect(try await h.agentDecode(UserHistorySnapshot.self, agent) { $0.history(withReply: $1) }.connections.isEmpty)
        await h.shutdown()
    }

    @Test("an incoming connection is explained by the rules for incoming connections and this Mac's port")
    func anIncomingConnectionIsExplained() async throws {
        var rule = Rule(id: "ssh", action: .deny)
        rule.direction = .incoming
        rule.ports = [PortRange(22)]
        let h = try await harness([rule])
        let agent = h.connectAgent()
        #expect(try await explain(ExplainRequest(address: "198.51.100.7", port: 22, direction: .incoming), h, agent).connection.action == .deny)
        #expect(try await explain(ExplainRequest(address: "198.51.100.7", port: 22), h, agent).connection.action == .allow)
        await h.shutdown()
    }

    @Test("a rule about a program counts only for that program, and an address rule only with an address")
    func programAndAddressRules() async throws {
        var program = Rule(id: "program", action: .deny, destination: Destination(.host, "a.example"))
        program.process = IdentityPattern(path: "/bin/app")
        let address = Rule(id: "address", action: .deny, destination: Destination(.ip, "198.51.100.9"))
        let h = try await harness([program, address])
        let agent = h.connectAgent()
        #expect(try await explain(ExplainRequest(host: "a.example"), h, agent).connection.action == .allow)
        let named = try await explain(ExplainRequest(host: "a.example", process: ProcessIdentity(path: "/bin/app")), h, agent)
        #expect(named.connection.rule?.ruleID == "program")
        #expect(named.lookup?.blockedBy == nil || named.lookup?.blockedBy?.ruleID == "program")
        let numeric = try await explain(ExplainRequest(address: "198.51.100.9"), h, agent)
        #expect(numeric.connection.rule?.ruleID == "address")
        #expect(numeric.lookup == nil)
        await h.shutdown()
    }

    @Test("a program of macOS is let through without a rule, as a running one is, and a rule still comes first")
    func aProgramOfMacOSIsLetThrough() async throws {
        let h = try await harness(mode: .interactive)
        let agent = h.connectAgent()
        func verdict(_ path: String, host: String = "a.example", apple: Bool?, port: UInt16 = 443, _ transport: Transport = .tcp) async throws
            -> ExplainedVerdict
        {
            let request = ExplainRequest(host: host, port: port, transport: transport, process: ProcessIdentity(path: path), isAppleProgram: apple)
            return try await explain(request, h, agent).connection
        }
        let service = try await verdict("/usr/libexec/helpd", apple: true)
        #expect(service.action == .allow && service.cause == .appleProgram)
        #expect(try await verdict("/usr/libexec/helpd", apple: nil).action == .ask)
        #expect(try await verdict("/usr/bin/curl", apple: true).action == .ask, "a tool that runs somebody else's script gets no free pass")
        #expect(try await verdict("/usr/sbin/mDNSResponder", apple: true, port: 53, .udp).cause == .nameLookup)
        let blocked = try await verdict("/usr/libexec/helpd", host: "ads.example", apple: true)
        #expect(blocked.action == .deny && blocked.cause == nil)
        await h.shutdown()
    }

    @Test("a helper counts as it does for a running connection: in rules, and for what macOS's programs may do")
    func aHelperCounts() async throws {
        var rule = Rule(id: "via", action: .deny, destination: Destination(.host, "b.example"))
        rule.helper = IdentityPattern(path: "/usr/bin/ssh")
        let h = try await harness([rule], mode: .interactive)
        let agent = h.connectAgent()
        func verdict(_ helper: String?, apple: Bool?, host: String = "a.example", port: UInt16 = 443, program: Bool = true) async throws -> ExplainedVerdict {
            let request = ExplainRequest(
                host: host, port: port, process: ProcessIdentity(path: "/Applications/Editor"), isAppleProgram: program,
                helper: helper.map { ProcessIdentity(path: $0) }, isAppleHelper: apple)
            return try await explain(request, h, agent).connection
        }
        #expect(try await verdict(nil, apple: nil).cause == .appleProgram)
        #expect(try await verdict("/usr/libexec/helpd", apple: true).cause == .appleProgram)
        #expect(try await verdict("/opt/helper", apple: false).action == .ask, "somebody else's helper gets no free pass")
        #expect(try await verdict("/usr/bin/curl", apple: true).action == .ask)
        #expect(try await verdict("/usr/sbin/mDNSResponder", apple: true, port: 53, program: false).cause == .nameLookup)
        #expect(try await verdict("/usr/bin/ssh", apple: true, host: "b.example").rule?.ruleID == "via")
        await h.shutdown()
    }

    @Test("a switch that decides is named")
    func aSwitchThatDecidesIsNamed() async throws {
        let h = try await harness()
        let agent = h.connectAgent()
        await h.coordinator.setControls(TrafficControls(blockAllTraffic: true))
        #expect(try await explain(ExplainRequest(host: "a.example"), h, agent).connection.cause == .blockEverything)
        await h.coordinator.setControls(TrafficControls(filterEnabled: false))
        #expect(try await explain(ExplainRequest(host: "a.example"), h, agent).connection.cause == .protectionOff)
        await h.shutdown()
    }

    @Test("a malformed request is refused")
    func aMalformedRequestIsRefused() async throws {
        let h = try await harness()
        let agent = h.connectAgent()
        await #expect(throws: ServiceReplyError.self) { _ = try await explain(ExplainRequest(address: "not an address"), h, agent) }
        await #expect(throws: ServiceReplyError.self) { _ = try await explain(ExplainRequest(host: String(repeating: "a", count: 300)), h, agent) }
        await h.shutdown()
    }
}
