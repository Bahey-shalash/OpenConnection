import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// The "Allow Apple programs" and "Block All Traffic" settings as the coordinator applies them to a flow.
struct TrafficControlsTests {
    let now = Date(timeIntervalSince1970: 1_000)
    var principal: AgentPrincipal { AgentPrincipal(userID: 501, sessionID: "session-A") }
    let appleID = "audit-token:apple", otherID = "audit-token:other", helperID = "audit-token:helper"

    func flow(
        _ id: String = "f1", instance: String? = nil, path: String = "/usr/libexec/tool", address: String = "203.0.113.9", direction: Direction = .outgoing
    ) -> Flow {
        var result = Flow(
            id: id, process: ProcessIdentity(path: path, instanceID: instance ?? appleID), userID: 501, direction: direction, transport: .tcp,
            remoteAddress: address, remotePort: 443, timestamp: now)
        result.loginSessionID = "session-A"
        return result
    }

    func coordinator(
        _ policy: Policy = Policy(rules: []), apple: ScriptedApple? = nil, controls: TrafficControls = TrafficControls(),
        exemptions: BlockAllExemptions = BlockAllExemptions(),
        ancestry: any ProcessAncestryProviding = ScriptedAncestry(chains: [:]), recorder: DecisionRecorder? = nil
    ) async throws -> PolicyCoordinator {
        let service = try PolicyCoordinator(
            policy: policy, clock: ManualClock(now: now), observer: recorder, appleVerifier: apple ?? ScriptedApple([appleID, helperID]), ancestry: ancestry,
            blockAllExemptions: exemptions)
        await service.setControls(controls)
        return service
    }

    func decided(_ evaluation: Evaluation, sourceLocation: SourceLocation = #_sourceLocation) -> ServiceDecision? {
        if case .decided(let value) = evaluation { return value }
        Issue.record("Expected a decision", sourceLocation: sourceLocation)
        return nil
    }

    @Test("an Apple program with no matching rule is allowed without a prompt")
    func appleProgramWithNoMatchingRuleIsAllowedWithoutAPrompt() async throws {
        let recorder = DecisionRecorder()
        let service = try await coordinator(recorder: recorder)
        let result = try decided(await service.evaluate(flow(), principal: principal))
        #expect(result?.action == .allow)
        #expect(result?.reason == "Apple program allowed by setting")
        #expect(result?.ruleID == nil)
        #expect(result?.policyEvidence?.action == .ask, "the evidence keeps what the operation mode would have done")
        let pending = await service.pendingCount
        #expect(pending == 0)
        #expect(recorder.events.map(\.decision.reason) == ["Apple program allowed by setting"])
        #expect(recorder.events.first?.source == .policy)
        // The same flow again returns the same decision.
        let again = try decided(await service.evaluate(flow(), principal: principal))
        #expect(again?.reason == "Apple program allowed by setting")
        #expect(recorder.events.count == 1)
        // A program that is not Apple's still asks.
        guard case .pending = try await service.evaluate(flow("f2", instance: otherID), principal: principal) else {
            Issue.record("Non-Apple program must ask")
            return
        }
    }

    @Test("an Apple program is allowed in Silent Deny, and Silent Allow keeps its own reason")
    func appleProgramIsAllowedInSilentDenyAndSilentAllowKeepsItsOwnReason() async throws {
        let deny = try await coordinator(Policy(rules: [], mode: .silentDeny))
        let verdict1 = try decided(await deny.evaluate(flow(), principal: principal))
        #expect(verdict1?.reason == "Apple program allowed by setting")
        let verdict2 = try decided(await deny.evaluate(flow("f2", instance: otherID), principal: principal))
        #expect(verdict2?.action == .deny)
        // Silent Allow already allows: the engine's own reason stays.
        let allow = try await coordinator(Policy(rules: [], mode: .silentAllow))
        let verdict3 = try decided(await allow.evaluate(flow(), principal: principal))
        #expect(verdict3?.reason == "No matching rule; operation mode applies")
    }

    @Test("rules and blocklists always win over the Apple setting")
    func rulesAndBlocklistsAlwaysWinOverTheAppleSetting() async throws {
        var listed = Rule(id: "listed", action: .deny, destination: Destination(.domain, "tracker.example"))
        listed.groupID = "list"
        let rules = [
            Rule(id: "deny-ip", action: .deny, destination: Destination(.ip, "203.0.113.10")),
            Rule(id: "ask-ip", action: .ask, destination: Destination(.ip, "203.0.113.11")),
            Rule(id: "allow-ip", action: .allow, destination: Destination(.ip, "203.0.113.12")), listed
        ]
        let apple = ScriptedApple([appleID])
        let service = try await coordinator(Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)]), apple: apple)
        let denied = try decided(await service.evaluate(flow("a", address: "203.0.113.10"), principal: principal))
        #expect(denied?.action == .deny)
        #expect(denied?.ruleID == "deny-ip")
        guard case .pending(let asked) = try await service.evaluate(flow("b", address: "203.0.113.11"), principal: principal) else {
            Issue.record("An Ask rule still asks")
            return
        }
        #expect(asked.ruleID == "ask-ip")
        let allowed = try decided(await service.evaluate(flow("c", address: "203.0.113.12"), principal: principal))
        #expect(allowed?.ruleID == "allow-ip")
        var blocked = flow("d", address: "203.0.113.13")
        blocked.verifiedHostnames = ["tracker.example"]
        let hit = try decided(await service.evaluate(blocked, principal: principal))
        #expect(hit?.action == .deny)
        #expect(hit?.ruleID == "listed")
        #expect(hit?.policyEvidence?.blocklistHit?.kind == .domain)
        #expect(apple.questions == 0, "a flow a rule decided never reaches the signature check")
        // The same rules in Silent Deny: still the rule's verdicts.
        let silent = try await coordinator(Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)], mode: .silentDeny), apple: apple)
        let verdict4 = try decided(await silent.evaluate(flow("e", address: "203.0.113.10"), principal: principal))
        #expect(verdict4?.ruleID == "deny-ip")
    }

    @Test("the helper must be Apple too")
    func helperMustBeAppleToo() async throws {
        let service = try await coordinator(apple: ScriptedApple([appleID, helperID]))
        var viaApple = flow("v1")
        viaApple.helper = ProcessIdentity(path: "/usr/libexec/helper", instanceID: helperID)
        let verdict5 = try decided(await service.evaluate(viaApple, principal: principal))
        #expect(verdict5?.reason == "Apple program allowed by setting")
        var viaOther = flow("v2")
        viaOther.helper = ProcessIdentity(path: "/tmp/helper", instanceID: otherID)
        guard case .pending = try await service.evaluate(viaOther, principal: principal) else {
            Issue.record("An Apple app via a third-party helper must ask")
            return
        }
        var otherViaApple = flow("v3", instance: otherID)
        otherViaApple.helper = ProcessIdentity(path: "/usr/libexec/helper", instanceID: helperID)
        guard case .pending = try await service.evaluate(otherViaApple, principal: principal) else {
            Issue.record("A third-party app via an Apple helper must ask")
            return
        }
    }

    @Test("a path or a claimed name is never enough to be Apple")
    func pathsAndClaimedNamesAreNeverEnoughToBeApple() async throws {
        let apple = ScriptedApple([])
        let service = try await coordinator(apple: apple)
        var lookalike = flow("l1", instance: otherID, path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder")
        lookalike.process.codeIdentifier = "com.apple.finder"
        guard case .pending = try await service.evaluate(lookalike, principal: principal) else {
            Issue.record("An Apple-looking path and identifier prove nothing")
            return
        }
        var anonymous = flow("l2")
        anonymous.process.instanceID = nil
        guard case .pending = try await service.evaluate(anonymous, principal: principal) else {
            Issue.record("No process instance, no Apple")
            return
        }
        #expect(apple.questions == 1)
    }

    @Test("with the setting off prompts go on, and an identity change is never overridden")
    func settingOffKeepsPromptingAndAnIdentityChangeIsNeverOverridden() async throws {
        let off = try await coordinator(controls: TrafficControls(allowApplePrograms: false))
        guard case .pending = try await off.evaluate(flow(), principal: principal) else {
            Issue.record("Setting off must ask")
            return
        }
        let on = try await coordinator()
        let change = IdentityChange(severity: .modified, subjects: [])
        guard case .pending(let prompt) = try await on.evaluate(flow("g"), principal: principal, identityChange: change) else {
            Issue.record("A code-signature issue must ask")
            return
        }
        #expect(prompt.identityChange != nil)
        var unsatisfied = flow("h")
        unsatisfied.process.storedRequirement = .unsatisfied
        guard case .pending = try await on.evaluate(unsatisfied, principal: principal) else {
            Issue.record("An unsatisfied stored requirement must ask")
            return
        }
    }

    @Test("turning the Apple setting on resolves waiting Apple prompts")
    func turningTheAppleSettingOnResolvesWaitingApplePrompts() async throws {
        let recorder = DecisionRecorder()
        let service = try await coordinator(controls: TrafficControls(allowApplePrograms: false), recorder: recorder)
        _ = try await service.evaluate(flow("apple"), principal: principal)
        _ = try await service.evaluate(flow("other", instance: otherID), principal: principal)
        await service.setControls(TrafficControls(allowApplePrograms: true))
        let resolved = await service.decision(for: "apple")
        #expect(resolved?.action == .allow)
        #expect(resolved?.reason == "Apple program allowed by setting")
        let remaining = await service.decision(for: "other")
        #expect(remaining == nil, "the third-party prompt keeps waiting")
        let count = await service.pendingCount
        #expect(count == 1)
        #expect(recorder.events.last?.source == .policyChanged)
    }

    @Test("a policy re-evaluation honours the Apple setting")
    func policyReevaluationHonoursTheAppleSetting() async throws {
        let service = try await coordinator()
        await service.setControls(TrafficControls(allowApplePrograms: false))
        _ = try await service.evaluate(flow("apple"), principal: principal)
        await service.setControls(TrafficControls(allowApplePrograms: true))
        // Already resolved by setControls; a prompt raised with the setting off and a policy change to Silent Deny with it on:
        _ = try await service.evaluate(flow("x", instance: otherID), principal: principal)
        try await service.replacePolicy(Policy(rules: [], mode: .silentDeny), pending: .reevaluate)
        let x = await service.decision(for: "x")
        #expect(x?.action == .deny)
    }

    /// OpenConnection's own processes are not asked about and not blocked by the mode when no rule covers them; imposters are.
    @Test("own connections are allowed whatever the mode")
    func ownConnectionsAreAllowedWhateverTheMode() async throws {
        let exemptions = BlockAllExemptions(identities: [.init(team: "TEAM123456", codeIdentifiers: ["local.openconnection.app"])])
        let service = try await coordinator(controls: TrafficControls(allowApplePrograms: false), exemptions: exemptions)
        func verdict(_ id: String, _ build: (inout Flow) -> Void) async throws -> ServiceDecision? {
            var value = flow(id, instance: otherID)
            value.remoteAddress = "1.1.1.1"
            build(&value)
            if case .pending = try await service.evaluate(value, principal: principal) { return nil }
            return await service.decision(for: id)
        }
        let own = try await verdict("own") {
            $0.process.teamIdentifier = "TEAM123456"
            $0.process.codeIdentifier = "local.openconnection.app"
        }
        #expect(own?.action == .allow)
        #expect(own?.reason == TrafficControls.ownTrafficReason)
        let imposter = try await verdict("imposter") {
            $0.process.path = "/Applications/OpenConnection.app/Contents/MacOS/OpenConnection"
            $0.process.codeIdentifier = "local.openconnection.app"
        }
        #expect(imposter?.reason != TrafficControls.ownTrafficReason)
    }
}
