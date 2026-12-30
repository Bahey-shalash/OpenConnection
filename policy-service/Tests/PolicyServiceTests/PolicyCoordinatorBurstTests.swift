import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import PolicyService

/// Equal connection attempts share one prompt, one answer decides them all, and a program that keeps trying leaves room for the others.
struct PolicyCoordinatorBurstTests {
    private let me = AgentPrincipal(userID: 501, sessionID: "1")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func coordinator(_ policy: Policy = Policy(rules: []), pending: Int = 256, observer: DecisionRecorder? = nil, clock: ManualClock? = nil) throws
        -> PolicyCoordinator
    {
        try PolicyCoordinator(policy: policy, maximumPending: pending, clock: clock ?? ManualClock(now: start), observer: observer)
    }
    private func flow(
        _ id: String, path: String = "/bin/a", instance: String = "p", user: UInt32 = 501, address: String = "192.0.2.7", names: [String]? = nil,
        port: UInt16 = 443, transport: Transport = .tcp, localPort: UInt16? = nil
    ) -> Flow {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: path, instanceID: instance), userID: user, direction: .outgoing, transport: transport,
            remoteAddress: address,
            remotePort: port, verifiedHostnames: names, timestamp: start)
        flow.loginSessionID = "1"
        flow.localPort = localPort
        return flow
    }
    private func isPending(_ evaluation: Evaluation) -> Bool {
        if case .pending = evaluation { return true }
        return false
    }

    @Test("a thousand retries make one prompt, and everyone else is still asked about")
    func aThousandRetries() async throws {
        let decisions = DecisionRecorder()
        let c = try coordinator(observer: decisions)
        for number in 0..<1_000 { _ = try await c.evaluate(flow("r\(number)", localPort: UInt16(number)), principal: me) }
        let prompt = try #require(await c.outstandingPrompts(for: me).first)
        #expect(await c.pendingCount == 1)
        #expect(prompt.attempts == 64)
        #expect(decisions.events.count == 936, "past its share each retry is denied at once")
        #expect(decisions.events.allSatisfy { $0.decision.action == .deny })
        // Another program, another user. The busy program itself has no share left for another server.
        #expect(isPending(try await c.evaluate(flow("other", path: "/bin/b"), principal: me)))
        #expect(isPending(try await c.evaluate(flow("user", user: 502), principal: AgentPrincipal(userID: 502, sessionID: "1"))))
        #expect(!isPending(try await c.evaluate(flow("server", address: "192.0.2.8"), principal: me)))

        let answer = try await c.respond(token: prompt.token, action: .allow, principal: me)
        #expect(answer.flowID == "r0")
        let answered = decisions.events.filter { $0.source == .userResponse }
        #expect(answered.map(\.flow.id) == (0..<64).map { "r\($0)" }, "each waiting connection is decided once")
        #expect(answered.allSatisfy { $0.decision.flowID == $0.flow.id && $0.decision.action == .allow && $0.decision.policyEvidence?.flowID == $0.flow.id })
        #expect(await c.decision(for: "r63")?.action == .allow)
        #expect(await c.pendingCount == 2)
        await #expect(throws: ServiceError.stalePrompt) { try await c.respond(token: prompt.token, action: .allow, principal: me) }
        #expect(isPending(try await c.evaluate(flow("again"), principal: me)), "the answer was for the waiting ones only")
    }

    @Test("only what the policy cannot tell apart is one question")
    func whatIsOneQuestion() async throws {
        let c = try coordinator()
        let named = ["x.example"]
        for (id, other) in [
            ("a", flow("a")), ("same", flow("same", localPort: 9)), ("port", flow("port", port: 80)), ("address", flow("address", address: "192.0.2.8")),
            ("process", flow("process", instance: "q")), ("name", flow("name", names: named)), ("name2", flow("name2", address: "2001:db8::1", names: named))
        ] { #expect(isPending(try await c.evaluate(other, principal: me)), "\(id)") }
        var asserted = flow("asserted")
        asserted.assertedHostname = "x.example"
        #expect(isPending(try await c.evaluate(asserted, principal: me)))
        var guessed = flow("guessed")
        guessed.suspectedHostnames = ["y.example", "x.example"]
        #expect(isPending(try await c.evaluate(guessed, principal: me)))
        let prompts = await c.outstandingPrompts(for: me)
        #expect(Set(prompts.map(\.flow.id)) == ["a", "port", "address", "process", "name", "asserted"])
        #expect(prompts.first { $0.flow.id == "a" }?.attempts == 3, "a guess at the site is no other question")
        #expect(prompts.first { $0.flow.id == "name" }?.attempts == 2, "one server with two addresses")
        #expect(prompts.first { $0.flow.id == "port" }?.attempts == nil)
    }

    /// Seen in the test VM: curl went on to the second address of a site and the person was asked about the same site again.
    @Test("a site is one question, whether macOS reports its verified name or not")
    func aVerifiedNameReportedOnlyOnceIsOneQuestion() async throws {
        let c = try coordinator()
        var reported = flow("first", names: ["x.example"])
        reported.assertedHostname = "X.example."
        #expect(isPending(try await c.evaluate(reported, principal: me)))
        #expect(isPending(try await c.evaluate(flow("second", address: "192.0.2.8", names: ["x.example"]), principal: me)))
        #expect(await c.pendingCount == 1)
        var other = flow("third", names: ["x.example"])
        other.assertedHostname = "y.example"
        #expect(isPending(try await c.evaluate(other, principal: me)))
        #expect(await c.pendingCount == 2, "a name that is not the verified one can decide something else")
    }

    @Test("an answer that stored a rule decides its own address, the new policy the others")
    func aStoredRule() async throws {
        let c = try coordinator()
        for (id, address) in [("a", "192.0.2.7"), ("b", "192.0.2.8"), ("c", "192.0.2.7"), ("d", "192.0.2.9")] {
            _ = try await c.evaluate(flow(id, address: address, names: ["x.example"]), principal: me)
        }
        let token = try #require(await c.outstandingPrompts(for: me).first).token
        _ = try await c.respond(token: token, action: .allow, principal: me, ruleID: "new")
        #expect(await c.decision(for: "c")?.ruleID == "new")
        #expect(await c.decision(for: "b") == nil)
        let left = try #require(await c.outstandingPrompts(for: me).first)
        #expect(left.token == token)
        #expect(left.flow.id == "b")
        #expect(left.attempts == 2)
        try await c.replacePolicy(Policy(rules: [Rule(id: "d-only", action: .deny, destination: Destination(.ip, "192.0.2.9"))]), pending: .reevaluate)
        #expect(await c.decision(for: "d")?.ruleID == "d-only")
        #expect(await c.outstandingPrompts(for: me).map(\.flow.id) == ["b"])
    }

    @Test("a site tried over TCP and QUIC asks once, and a rule for one of them leaves the other to the policy")
    func overTwoProtocols() async throws {
        let c = try coordinator()
        func ask(_ round: String) async throws -> UUID {
            _ = try await c.evaluate(flow("quic\(round)", names: ["x.example"], transport: .udp), principal: me)
            _ = try await c.evaluate(flow("tcp\(round)", names: ["x.example"]), principal: me)
            let prompts = await c.outstandingPrompts(for: me)
            #expect(prompts.count == 1)
            return try #require(prompts.first).token
        }
        _ = try await c.respond(token: ask("1"), action: .allow, principal: me)
        #expect(await c.decision(for: "tcp1")?.action == .allow, "an answer without a rule is for both")
        _ = try await c.respond(token: ask("2"), action: .deny, principal: me, ruleID: "udp-only")
        #expect(await c.decision(for: "tcp2") == nil)
        #expect(await c.outstandingPrompts(for: me).map(\.flow.id) == ["tcp2"])
        try await c.replacePolicy(Policy(rules: [Rule(id: "site", action: .allow, destination: Destination(.host, "x.example"))]), pending: .reevaluate)
        #expect(await c.pendingCount == 0)
        // Only port 443 has the two: a DNS server or a game over TCP and UDP is asked about separately.
        try await c.replacePolicy(Policy(rules: []))
        for transport in [Transport.tcp, .udp] { _ = try await c.evaluate(flow("dns\(transport)", port: 5_300, transport: transport), principal: me) }
        #expect(await c.outstandingPrompts(for: me).count == 2)
    }

    @Test("a closed connection leaves its prompt to the next one, and the deadline ends them together")
    func closingAndExpiring() async throws {
        let clock = ManualClock(now: start)
        let decisions = DecisionRecorder()
        let c = try coordinator(observer: decisions, clock: clock)
        let owner = UUID()
        for id in ["a", "b", "c"] { _ = try await c.evaluateProvider(flow(id), principal: me, owner: owner) }
        let token = try #require(await c.outstandingPrompts(for: me).first).token
        #expect(await c.retireProvider(flowID: "a", owner: owner))
        let next = try #require(await c.outstandingPrompts(for: me).first)
        #expect(next.token == token)
        #expect(next.flow.id == "b")
        clock.advance(by: 31)
        await c.expire(at: clock.now())
        #expect(await c.pendingCount == 0)
        #expect(decisions.events.map(\.flow.id) == ["b", "c"])
        #expect(decisions.events.allSatisfy { $0.source == .promptExpired && $0.decision.action == .deny })
        #expect(await c.nextDeadline() == nil)
        // The last connection of a prompt takes it along, and the same question may be asked anew.
        _ = try await c.evaluateProvider(flow("d"), principal: me, owner: owner)
        #expect(await c.retireProvider(flowID: "d", owner: owner))
        #expect(await c.pendingCount == 0)
        #expect(isPending(try await c.evaluate(flow("e"), principal: me)))
    }

    @Test("the limit for everyone counts connections, not prompts")
    func theLimitForEveryone() async throws {
        let c = try coordinator(pending: 3)
        for id in ["a", "b", "c"] { #expect(isPending(try await c.evaluate(flow(id), principal: me))) }
        #expect(!isPending(try await c.evaluate(flow("x", path: "/bin/b"), principal: me)))
        #expect(await c.decision(for: "x")?.reason == "Pending prompt limit reached")
    }
}
