import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Testing
import TrafficStats

@testable import PolicyService

/// Prompt answers, rules stored with them, and cancelling the prompts of ended processes.
extension AgentEndpointIntegrationTests {
    func cancel(_ h: ServiceHarness, _ agent: NSXPCConnection, _ token: UUID, others: Bool = false) async throws -> PromptCancelResult {
        let payload = try WireCoding.encoder.encode(PromptCancelRequest(token: token, includeOtherTerminatedOfSameExecutable: others))
        return try await h.agentDecode(PromptCancelResult.self, agent) { $0.cancelPrompt(payload: payload, withReply: $1) }
    }

    func allowRule(_ id: String, address: String = "192.0.2.7") -> Rule {
        Rule(id: id, action: .allow, destination: Destination(.ip, address))
    }

    @Test("cancel only works for ended processes and cancel all is limited to the same executable")
    func cancelOnlyWorksForEndedProcessesAndCancelAllIsLimitedToTheSameExecutable() async throws {
        let live = ScriptedLiveness(["pA": false, "pA2": false, "pB": true, "pC": false])
        let h = try await ServiceHarness.make(liveness: live)
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        // Five prompts of three executables (a2 goes to another server than a1). /bin/a: instances pA and pA2 ended; /bin/b: pB still runs; /bin/c: pC ended.
        for (id, path, instance) in [("a1", "/bin/a", "pA"), ("a2", "/bin/a", "pA"), ("a3", "/bin/a", "pA2"), ("b1", "/bin/b", "pB"), ("c1", "/bin/c", "pC")] {
            let flow = h.manualFlow(id, path: path, instance: instance, address: id == "a2" ? "192.0.2.8" : "192.0.2.7")
            if case .decided = try await h.coordinator.evaluate(flow, principal: h.principal) { Issue.record("Expected prompt") }
        }
        let prompts = try await h.prompts(agent)
        func token(_ id: String) throws -> UUID { try #require(prompts.first { $0.flow.id == id }).token }
        // The service reports which processes have ended; the client never says so.
        #expect(
            Dictionary(uniqueKeysWithValues: prompts.map { ($0.flow.id, $0.processEnded) }) == ["a1": true, "a2": true, "a3": true, "b1": false, "c1": true])
        // A running process cannot be cancelled.
        await expectFailure(.invalid("process-running")) { _ = try await self.cancel(h, agent, try token("b1")) }
        // One prompt: only that one goes.
        let single = try await cancel(h, agent, try token("a1"))
        #expect(try single.cancelled == [token("a1")])
        let decided = await h.coordinator.decision(for: "a1")
        #expect(decided?.action == .deny)
        #expect(decided?.reason == "Cancelled: the process ended")
        #expect(decided?.ruleID == nil)
        // A second cancel of the same prompt is stale.
        await expectFailure(.stalePrompt) { _ = try await self.cancel(h, agent, try token("a1")) }
        // "Cancel all" of a2: the other ended attempts of /bin/a (a3, from another dead instance), not b1 (running) and not c1 (other executable).
        let group = try await cancel(h, agent, try token("a2"), others: true)
        #expect(try Set(group.cancelled) == [token("a2"), token("a3")])
        let remaining = try await h.prompts(agent)
        #expect(Set(remaining.map(\.flow.id)) == ["b1", "c1"])
        // Every ended prompt of the caller at once.
        let all = try await h.agentDecode(PromptCancelResult.self, agent) { $0.cancelTerminatedPrompts(withReply: $1) }
        #expect(try all.cancelled == [token("c1")])
        let last = try await h.prompts(agent)
        #expect(last.map(\.flow.id) == ["b1"])
        // The process ends later: now it can be cancelled.
        live.set("pB", alive: false)
        let nowEnded = try await h.prompts(agent)
        #expect(nowEnded.first?.processEnded == true)
        let done = try await h.agentDecode(PromptCancelResult.self, agent) { $0.cancelTerminatedPrompts(withReply: $1) }
        #expect(done.cancelled.count == 1)
        // A cancelled prompt never reaches the monitor as traffic.
        let rows = try await h.hub.connections(userID: geteuid(), TrafficConnectionsQuery())
        #expect(rows.isEmpty, "cancelled flows are neither allowed nor denied traffic")
        await h.shutdown()
    }

    @Test("another users prompt cannot be cancelled and the ticker notices ended processes")
    func anotherUsersPromptCannotBeCancelledAndTheTickerNoticesEndedProcesses() async throws {
        let live = ScriptedLiveness(["p1": false])
        let h = try await ServiceHarness.make(liveness: live)
        defer { Task { await h.shutdown() } }
        guard case .pending(let prompt) = try await h.coordinator.evaluate(h.manualFlow("f1", path: "/bin/a", instance: "p1"), principal: h.principal) else {
            Issue.record("Expected prompt")
            return
        }
        let stranger = AgentPrincipal(userID: geteuid() &+ 1, sessionID: "audit-session:9")
        do {
            _ = try await h.coordinator.cancelPrompt(token: prompt.token, principal: stranger)
            Issue.record("Cancelled another user's prompt")
        } catch ServiceError.unauthorized {}
        do {
            let none = try await h.coordinator.cancelTerminatedPrompts(principal: stranger)
            #expect(none.isEmpty)
        }
        // Without any RPC a sweep (the ticker's job) finds the ended process and announces a prompt change.
        let recorder = ChangeRecorder()
        let connection = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(connection) { $0.subscribeToChanges(withReply: $1) }
        let found = await h.coordinator.refreshProcessLiveness()
        #expect(found == 1)
        let announced = await recorder.waitFor { $0.contains(.prompts) }
        #expect(announced)
        let again = await h.coordinator.refreshProcessLiveness()
        #expect(again == 0, "an ended process is reported once")
        await h.shutdown()
    }

    @Test("reply with rule stores rule answers prompt and decides later flows")
    func replyWithRuleStoresRuleAnswersPromptAndDecidesLaterFlows() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let first = try await h.admit(provider, address: "192.0.2.7")
        #expect(first.evaluation.state == .pending)
        let second = try await h.admit(provider, address: "192.0.2.7")  // second prompt for the same destination, still pending
        #expect(second.evaluation.state == .pending)
        let prompts = try await h.prompts(agent)
        let prompt = try #require(prompts.first { $0.flow.id == first.id.uuidString })
        var rule = allowRule("")  // empty ID: the service picks one
        rule.process = IdentityPattern(path: h.executablePath)
        rule.notes = "from alert"
        let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        #expect(result.ruleStored)
        let storedID = try #require(result.ruleID)
        #expect(storedID.hasPrefix("prompt-"))
        #expect(result.decision.action == .allow)
        #expect(result.decision.ruleID == storedID, "the new rule is the attribution of the answered flow")
        #expect(result.revision == 2)
        // The other waiting prompt is re-evaluated against the new policy and decided by the stored rule.
        let verdict = try await h.providerCall(provider) { $0.poll(flowID: second.id.uuidString, withReply: $1) }
        let decided = try WireCoding.decoder.decode(ProviderEvaluation.self, from: verdict)
        #expect(decided.state == .decided)
        #expect(decided.decision?.action == .allow)
        #expect(decided.decision?.ruleID == storedID)
        // A new flow is decided immediately.
        let third = try await h.admit(provider, address: "192.0.2.7")
        #expect(third.evaluation.decision?.ruleID == storedID)
        // Saved in the encrypted store, not only in memory.
        let reloaded = try await EncryptedConfigurationStore(url: h.directory.appendingPathComponent("configuration.enc"), keys: h.keys).load()
        #expect(reloaded?.revision == 2)
        #expect(reloaded?.configuration.policy.rules.map(\.id) == [storedID])
        #expect(reloaded?.configuration.policy.rules.first?.notes == "from alert")
        let raw = try Data(contentsOf: h.directory.appendingPathComponent("configuration.enc"))
        #expect(!(String(decoding: raw, as: UTF8.self).contains("192.0.2.7")))
        await h.shutdown()
    }

    @Test("reply rule validation leaves prompt pending and old respond still works")
    func replyRuleValidationLeavesPromptPendingAndOldRespondStillWorks() async throws {
        let h = try await ServiceHarness.make(rules: [allowRule("existing", address: "192.0.2.50")])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let flow = try await h.admit(provider, address: "198.51.100.1")
        let prompt = try await h.prompts(agent).first!
        func send(_ reply: PromptReply) async throws -> PromptReplyResult {
            let payload = try WireCoding.encoder.encode(reply)
            return try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        }
        // Action mismatch, duplicate ID, invalid destination: all rejected, prompt untouched.
        await expectFailure(.invalid("Rule action must match the reply")) {
            _ = try await send(PromptReply(token: prompt.token, action: .allow, rule: Rule(id: "x", action: .deny)))
        }
        await expectFailure(.invalid("A rule with this ID already exists")) {
            _ = try await send(PromptReply(token: prompt.token, action: .allow, rule: allowRule("existing")))
        }
        do {
            _ = try await send(
                PromptReply(token: prompt.token, action: .allow, rule: Rule(id: "bad", action: .allow, destination: Destination(.ip, "not-an-ip"))))
            Issue.record("Invalid destination accepted")
        } catch let error as ServiceReplyError {
            guard case .invalid = error else {
                Issue.record("\(error)")
                return
            }
        }
        let stillPending = try await h.prompts(agent)
        #expect(stillPending.count == 1)
        let revisions = try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.configurationRevisions(withReply: $1) }
        #expect(revisions.revision == 1, "nothing was written")
        // A bare reply through the new call behaves like the old respond.
        let bare = try await send(PromptReply(token: prompt.token, action: .deny))
        #expect(!bare.ruleStored)
        #expect(bare.decision.action == .deny)
        // The old call still works for another prompt.
        let other = try await h.admit(provider, address: "198.51.100.2")
        let old = try await h.prompts(agent).first { $0.flow.id == other.id.uuidString }!
        let decision = try await h.agentDecode(ServiceDecision.self, agent) { $0.respond(token: old.token.uuidString, action: "allow", withReply: $1) }
        #expect(decision.action == .allow)
        _ = flow
        await h.shutdown()
    }

    @Test("lifetime tokens come from the service and once is not stored")
    func lifetimeTokensComeFromTheServiceAndOnceIsNotStored() async throws {
        let h = try await ServiceHarness.make(bootID: "boot:fixed-test-boot")
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        func prompt(_ address: String) async throws -> Prompt {
            let admitted = try await h.admit(provider, address: address)
            return try await h.prompts(agent).first { $0.flow.id == admitted.id.uuidString }!
        }
        func reply(_ prompt: Prompt, _ rule: Rule) async throws -> PromptReplyResult {
            let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
            return try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        }
        var restart = allowRule("until-restart", address: "192.0.2.21")
        restart.lifetime = Lifetime(.untilRestart)
        let p1 = try await prompt("192.0.2.21")
        #expect(p1.flow.bootID == "boot:fixed-test-boot")
        _ = try await reply(p1, restart)
        var exit = allowRule("until-exit", address: "192.0.2.22")
        exit.lifetime = Lifetime(.untilProcessExit)
        let p2 = try await prompt("192.0.2.22")
        _ = try await reply(p2, exit)
        var forged = allowRule("forged", address: "192.0.2.23")
        forged.lifetime = Lifetime(.untilProcessExit, token: "someone-else")
        let p3 = try await prompt("192.0.2.23")
        await expectFailure(.invalid("Lifetime token does not belong to this connection")) { _ = try await reply(p3, forged) }
        var once = allowRule("once", address: "192.0.2.24")
        once.lifetime = Lifetime(.once)
        let p4 = try await prompt("192.0.2.24")
        let onceResult = try await reply(p4, once)
        #expect(!onceResult.ruleStored)
        #expect(onceResult.decision.action == .allow)
        let snapshot = try await h.agentDecode(ConfigurationSnapshot.self, agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
        let byID = Dictionary(uniqueKeysWithValues: snapshot.configuration.policy.rules.map { ($0.id, $0) })
        #expect(Set(byID.keys) == ["until-restart", "until-exit"])
        #expect(byID["until-restart"]?.lifetime?.token == "boot:fixed-test-boot")
        #expect(byID["until-exit"]?.lifetime?.token == p2.flow.process.instanceID)
        // The "until restart" rule matches the next flow of this boot.
        let next = try await h.admit(provider, address: "192.0.2.21")
        #expect(next.evaluation.decision?.ruleID == "until-restart")
        await h.shutdown()
    }

    @Test("a prompt rule for everyone needs the same rights as any global rule")
    func aPromptRuleForEveryoneNeedsTheSameRightsAsAnyGlobalRule() async throws {
        let h = try await ServiceHarness.make(writers: [me &+ 1])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        _ = try await h.admit(provider, address: "192.0.2.41")
        let prompt = try await h.prompts(agent).first!
        func send(_ rule: Rule?) async throws -> PromptReplyResult {
            let payload = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
            return try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: payload, withReply: $1) }
        }
        let global = Rule(id: "from-alert", action: .allow, destination: Destination(.ip, "192.0.2.41"))
        await expectFailure(.unauthorized) { _ = try await send(global) }
        var own = global
        own.userID = me
        let answered = try await send(own)
        #expect(answered.ruleStored)
        await h.shutdown()
    }

    @Test("answers without a rule are not writes and stay available to terminal clients")
    func answersWithoutARuleAreNotWritesAndStayAvailableToTerminalClients() async throws {
        let h = try await ServiceHarness.make(origin: .terminal)
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        _ = try await h.admit(provider, address: "192.0.2.50")
        let prompt = try await h.prompts(agent).first!
        let rule = Rule(id: "x", action: .allow, destination: Destination(.ip, "192.0.2.50"))
        let withRule = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .allow, rule: rule))
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.respondWithRule(payload: withRule, withReply: $1) } }
        let bare = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .deny))
        let result = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: bare, withReply: $1) }
        #expect(result.decision.action == .deny)
        await h.shutdown()
    }
}
