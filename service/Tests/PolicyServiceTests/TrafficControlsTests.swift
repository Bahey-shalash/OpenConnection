import XCTest
import Clocks
import Foundation
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire

/// Records the final decisions the coordinator makes.
final class DecisionRecorder: DecisionObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DecisionEvent] = []
    func decisionMade(_ event: DecisionEvent) {
        lock.lock()
        stored.append(event)
        lock.unlock()
    }
    var events: [DecisionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
/// Apple is whatever the test says; counts the questions.
final class ScriptedApple: ApplePlatformVerifying, @unchecked Sendable {
    private let lock = NSLock()
    private var apple: Set<String>
    private var asked = 0
    init(_ apple: Set<String> = []) { self.apple = apple }
    func isAppleProgram(instanceID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        asked += 1
        return apple.contains(instanceID)
    }
    var questions: Int {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }
}
struct ScriptedAncestry: ProcessAncestryProviding {
    var chains: [String: [ProcessAncestor]]
    func ancestors(ofInstanceID instanceID: String) -> [ProcessAncestor]? { chains[instanceID] }
}
/// A full-size audit token text for a made-up process (only pid and pid version are meaningful).
func syntheticInstanceID(pid: Int32, version: UInt32 = 7) -> String {
    var token = Data(count: AuditProcessIdentity.auditTokenByteCount)
    token.withUnsafeMutableBytes {
        $0.storeBytes(of: pid, toByteOffset: 20, as: Int32.self)
        $0.storeBytes(of: version, toByteOffset: 28, as: UInt32.self)
    }
    return InstanceToken.instanceID(token)
}

final class TrafficControlsTests: XCTestCase, @unchecked Sendable {
    let now = Date(timeIntervalSince1970: 1_000)
    var principal: AgentPrincipal { AgentPrincipal(userID: 501, sessionID: "session-A") }
    let appleID = "audit-token:apple", otherID = "audit-token:other", helperID = "audit-token:helper"
    func flow(_ id: String = "f1", instance: String? = nil, path: String = "/usr/bin/curl", address: String = "203.0.113.9", direction: Direction = .outgoing)
        -> Flow
    {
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
            policy: policy, observer: recorder, appleVerifier: apple ?? ScriptedApple([appleID, helperID]), ancestry: ancestry, blockAllExemptions: exemptions)
        await service.setControls(controls)
        return service
    }
    private func decided(_ evaluation: Evaluation, file: StaticString = #filePath, line: UInt = #line) -> ServiceDecision? {
        if case .decided(let value) = evaluation { return value }
        XCTFail("Expected a decision", file: file, line: line)
        return nil
    }

    // MARK: settings

    func testSettingsDefaultsAndKeys() {
        let defaults = ServiceSettings(json: Data("{}".utf8))
        XCTAssertTrue(defaults.allowApplePrograms)
        XCTAssertFalse(defaults.blockAllTraffic)
        XCTAssertEqual(TrafficControls(defaults), TrafficControls(allowApplePrograms: true, blockAllTraffic: false))
        let nested = ServiceSettings(json: Data(#"{"schema":1,"settings":{"general":{"allowApplePrograms":false,"blockAllTraffic":true}}}"#.utf8))
        XCTAssertFalse(nested.allowApplePrograms)
        XCTAssertTrue(nested.blockAllTraffic)
        let flat = ServiceSettings(json: Data(#"{"allowApplePrograms":false,"blockAllTraffic":true}"#.utf8))
        XCTAssertFalse(flat.allowApplePrograms)
        XCTAssertTrue(flat.blockAllTraffic)
        // The nested key wins over a flat one; other sections do not leak in.
        let both = ServiceSettings(
            json: Data(#"{"allowApplePrograms":false,"settings":{"general":{"allowApplePrograms":true},"security":{"blockAllTraffic":true}}}"#.utf8))
        XCTAssertTrue(both.allowApplePrograms)
        XCTAssertFalse(both.blockAllTraffic)
        // A value of the wrong type is ignored, not read as true.
        let wrong = ServiceSettings(json: Data(#"{"settings":{"general":{"allowApplePrograms":"no","blockAllTraffic":"yes"}}}"#.utf8))
        XCTAssertTrue(wrong.allowApplePrograms)
        XCTAssertFalse(wrong.blockAllTraffic)
    }

    // MARK: allow Apple programs

    func testAppleProgramWithNoMatchingRuleIsAllowedWithoutAPrompt() async throws {
        let recorder = DecisionRecorder()
        let service = try await coordinator(recorder: recorder)
        let result = try decided(await service.evaluate(flow(), principal: principal, now: now))
        XCTAssertEqual(result?.action, .allow)
        XCTAssertEqual(result?.reason, "Apple program allowed by setting")
        XCTAssertNil(result?.ruleID)
        XCTAssertEqual(result?.policyEvidence?.action, .ask, "the evidence keeps what the operation mode would have done")
        let pending = await service.pendingCount
        XCTAssertEqual(pending, 0)
        XCTAssertEqual(recorder.events.map(\.decision.reason), ["Apple program allowed by setting"])
        XCTAssertEqual(recorder.events.first?.source, .policy)
        // The same flow again returns the same decision.
        let again = try decided(await service.evaluate(flow(), principal: principal, now: now))
        XCTAssertEqual(again?.reason, "Apple program allowed by setting")
        XCTAssertEqual(recorder.events.count, 1)
        // A program that is not Apple's still asks.
        guard case .pending = try await service.evaluate(flow("f2", instance: otherID), principal: principal, now: now) else {
            return XCTFail("Non-Apple program must ask")
        }
    }

    func testAppleProgramIsAllowedInSilentDenyAndSilentAllowKeepsItsOwnReason() async throws {
        let deny = try await coordinator(Policy(rules: [], mode: .silentDeny))
        let verdict1 = try decided(await deny.evaluate(flow(), principal: principal, now: now))
        XCTAssertEqual(verdict1?.reason, "Apple program allowed by setting")
        let verdict2 = try decided(await deny.evaluate(flow("f2", instance: otherID), principal: principal, now: now))
        XCTAssertEqual(verdict2?.action, .deny)
        // Silent Allow already allows: the engine's own reason stays.
        let allow = try await coordinator(Policy(rules: [], mode: .silentAllow))
        let verdict3 = try decided(await allow.evaluate(flow(), principal: principal, now: now))
        XCTAssertEqual(verdict3?.reason, "No matching rule; operation mode applies")
    }

    func testRulesAndBlocklistsAlwaysWinOverTheAppleSetting() async throws {
        var listed = Rule(id: "listed", action: .deny, destination: Destination(.domain, "tracker.example"))
        listed.groupID = "list"
        let rules = [
            Rule(id: "deny-ip", action: .deny, destination: Destination(.ip, "203.0.113.10")),
            Rule(id: "ask-ip", action: .ask, destination: Destination(.ip, "203.0.113.11")),
            Rule(id: "allow-ip", action: .allow, destination: Destination(.ip, "203.0.113.12")), listed
        ]
        let apple = ScriptedApple([appleID])
        let service = try await coordinator(Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)]), apple: apple)
        let denied = try decided(await service.evaluate(flow("a", address: "203.0.113.10"), principal: principal, now: now))
        XCTAssertEqual(denied?.action, .deny)
        XCTAssertEqual(denied?.ruleID, "deny-ip")
        guard case .pending(let asked) = try await service.evaluate(flow("b", address: "203.0.113.11"), principal: principal, now: now) else {
            return XCTFail("An Ask rule still asks")
        }
        XCTAssertEqual(asked.ruleID, "ask-ip")
        let allowed = try decided(await service.evaluate(flow("c", address: "203.0.113.12"), principal: principal, now: now))
        XCTAssertEqual(allowed?.ruleID, "allow-ip")
        var blocked = flow("d", address: "203.0.113.13")
        blocked.verifiedHostnames = ["tracker.example"]
        let hit = try decided(await service.evaluate(blocked, principal: principal, now: now))
        XCTAssertEqual(hit?.action, .deny)
        XCTAssertEqual(hit?.ruleID, "listed")
        XCTAssertEqual(hit?.policyEvidence?.blocklistHit?.kind, .domain)
        XCTAssertEqual(apple.questions, 0, "a flow a rule decided never reaches the signature check")
        // The same rules in Silent Deny: still the rule's verdicts.
        let silent = try await coordinator(Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)], mode: .silentDeny), apple: apple)
        let verdict4 = try decided(await silent.evaluate(flow("e", address: "203.0.113.10"), principal: principal, now: now))
        XCTAssertEqual(verdict4?.ruleID, "deny-ip")
    }

    func testHelperMustBeAppleToo() async throws {
        let service = try await coordinator(apple: ScriptedApple([appleID, helperID]))
        var viaApple = flow("v1")
        viaApple.helper = ProcessIdentity(path: "/usr/libexec/helper", instanceID: helperID)
        let verdict5 = try decided(await service.evaluate(viaApple, principal: principal, now: now))
        XCTAssertEqual(verdict5?.reason, "Apple program allowed by setting")
        var viaOther = flow("v2")
        viaOther.helper = ProcessIdentity(path: "/tmp/helper", instanceID: otherID)
        guard case .pending = try await service.evaluate(viaOther, principal: principal, now: now) else {
            return XCTFail("An Apple app via a third-party helper must ask")
        }
        var otherViaApple = flow("v3", instance: otherID)
        otherViaApple.helper = ProcessIdentity(path: "/usr/libexec/helper", instanceID: helperID)
        guard case .pending = try await service.evaluate(otherViaApple, principal: principal, now: now) else {
            return XCTFail("A third-party app via an Apple helper must ask")
        }
    }

    func testPathsAndClaimedNamesAreNeverEnoughToBeApple() async throws {
        let apple = ScriptedApple([])
        let service = try await coordinator(apple: apple)
        var lookalike = flow("l1", instance: otherID, path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder")
        lookalike.process.codeIdentifier = "com.apple.finder"
        guard case .pending = try await service.evaluate(lookalike, principal: principal, now: now) else {
            return XCTFail("An Apple-looking path and identifier prove nothing")
        }
        var anonymous = flow("l2")
        anonymous.process.instanceID = nil
        guard case .pending = try await service.evaluate(anonymous, principal: principal, now: now) else { return XCTFail("No process instance, no Apple") }
        XCTAssertEqual(apple.questions, 1)
    }

    func testSettingOffKeepsPromptingAndAnIdentityChangeIsNeverOverridden() async throws {
        let off = try await coordinator(controls: TrafficControls(allowApplePrograms: false))
        guard case .pending = try await off.evaluate(flow(), principal: principal, now: now) else { return XCTFail("Setting off must ask") }
        let on = try await coordinator()
        let change = IdentityChange(severity: .modified, subjects: [])
        guard case .pending(let prompt) = try await on.evaluate(flow("g"), principal: principal, now: now, identityChange: change) else {
            return XCTFail("A code-signature issue must ask")
        }
        XCTAssertNotNil(prompt.identityChange)
        var unsatisfied = flow("h")
        unsatisfied.process.storedRequirement = .unsatisfied
        guard case .pending = try await on.evaluate(unsatisfied, principal: principal, now: now) else {
            return XCTFail("An unsatisfied stored requirement must ask")
        }
    }

    func testTurningTheAppleSettingOnResolvesWaitingApplePrompts() async throws {
        let recorder = DecisionRecorder()
        let service = try await coordinator(controls: TrafficControls(allowApplePrograms: false), recorder: recorder)
        _ = try await service.evaluate(flow("apple"), principal: principal, now: now)
        _ = try await service.evaluate(flow("other", instance: otherID), principal: principal, now: now)
        await service.setControls(TrafficControls(allowApplePrograms: true))
        let resolved = await service.decision(for: "apple", now: now)
        XCTAssertEqual(resolved?.action, .allow)
        XCTAssertEqual(resolved?.reason, "Apple program allowed by setting")
        let remaining = await service.decision(for: "other", now: now)
        XCTAssertNil(remaining, "the third-party prompt keeps waiting")
        let count = await service.pendingCount
        XCTAssertEqual(count, 1)
        XCTAssertEqual(recorder.events.last?.source, .policyChanged)
    }

    func testPolicyReevaluationHonoursTheAppleSetting() async throws {
        let service = try await coordinator()
        await service.setControls(TrafficControls(allowApplePrograms: false))
        _ = try await service.evaluate(flow("apple"), principal: principal, now: now)
        await service.setControls(TrafficControls(allowApplePrograms: true))
        // Already resolved by setControls; a prompt raised with the setting off and a policy change to Silent Deny with it on:
        _ = try await service.evaluate(flow("x", instance: otherID), principal: principal, now: now)
        try await service.replacePolicy(Policy(rules: [], mode: .silentDeny), pending: .reevaluate)
        let x = await service.decision(for: "x", now: now)
        XCTAssertEqual(x?.action, .deny)
    }

    // MARK: the live check

    func testRealVerifierAnswersFromTheRunningCode() throws {
        let verifier = AuditTokenAppleVerifier(checker: CodeSignatureChecker(), clock: SystemClock())
        XCTAssertFalse(verifier.isAppleProgram(instanceID: "instance-A"))
        XCTAssertFalse(verifier.isAppleProgram(instanceID: "audit-token:not-base64!"))
        XCTAssertFalse(verifier.isAppleProgram(instanceID: syntheticInstanceID(pid: Int32.max)))
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer {
            sleeper.terminate()
            sleeper.waitUntilExit()
        }
        guard let token = ResponsibleProcess.Environment.live.auditToken(sleeper.processIdentifier) else { throw XCTSkip("no audit token for the child") }
        XCTAssertTrue(verifier.isAppleProgram(instanceID: InstanceToken.instanceID(token)))
        XCTAssertTrue(verifier.isAppleProgram(instanceID: InstanceToken.instanceID(token)), "the remembered answer is the same")
    }

    func testAppleProgramThroughTheProviderUsesTheRealSignatureCheck() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer {
            sleeper.terminate()
            sleeper.waitUntilExit()
        }
        guard let appleToken = ResponsibleProcess.Environment.live.auditToken(sleeper.processIdentifier) else { throw XCTSkip("no audit token for the child") }
        let provider = h.connectProvider()
        let apple = try await h.admit(provider, address: "198.51.100.20", token: appleToken)
        XCTAssertEqual(apple.evaluation.state, .decided)
        XCTAssertEqual(apple.evaluation.decision?.action, .allow)
        XCTAssertEqual(apple.evaluation.decision?.reason, "Apple program allowed by setting")
        // The test process itself (linker-signed) is not Apple's: it asks.
        let mine = try await h.admit(provider, address: "198.51.100.21")
        XCTAssertEqual(mine.evaluation.state, .pending)
        // Switch the setting off through the saved settings: the next Apple flow asks.
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: current.revision, data: Data(#"{"settings":{"general":{"allowApplePrograms":false}}}"#.utf8)))
        let off = try await h.admit(provider, address: "198.51.100.22", token: appleToken)
        XCTAssertEqual(off.evaluation.state, .pending)
    }

    // MARK: block everything

    func testBlockAllDeniesEverythingWithoutPromptsAndWithoutStoringRules() async throws {
        let recorder = DecisionRecorder()
        let rules = [Rule(id: "allow-all", action: .allow)]
        let service = try await coordinator(Policy(rules: rules, mode: .silentAllow), controls: TrafficControls(blockAllTraffic: true), recorder: recorder)
        for (index, direction) in [Direction.outgoing, .incoming].enumerated() {
            let result = try decided(await service.evaluate(flow("b\(index)", instance: otherID, direction: direction), principal: principal, now: now))
            XCTAssertEqual(result?.action, .deny)
            XCTAssertEqual(result?.reason, "Blocked: Block All Traffic is on")
            XCTAssertNil(result?.ruleID)
        }
        // Apple programs do not get through either, and a repeated flow keeps its decision.
        let verdict6 = try decided(await service.evaluate(flow("apple"), principal: principal, now: now))
        XCTAssertEqual(verdict6?.reason, "Blocked: Block All Traffic is on")
        let verdict7 = try decided(await service.evaluate(flow("apple"), principal: principal, now: now))
        XCTAssertEqual(verdict7?.action, .deny)
        let pending = await service.pendingCount
        XCTAssertEqual(pending, 0)
        XCTAssertEqual(recorder.events.count, 3)
        XCTAssertTrue(recorder.events.allSatisfy { $0.decision.action == .deny && $0.source == .policy })
        // The filter being off does not open the switch either.
        let off = try await coordinator(Policy(rules: [], filterEnabled: false), controls: TrafficControls(blockAllTraffic: true))
        let verdict8 = try decided(await off.evaluate(flow("z", instance: otherID), principal: principal, now: now))
        XCTAssertEqual(verdict8?.action, .deny)
    }

    func testBlockAllTakesEffectAtOnceAndEndsAtOnce() async throws {
        let service = try await coordinator()
        _ = try await service.evaluate(flow("waiting", instance: otherID), principal: principal, now: now)
        let allowedBefore = try decided(await service.evaluate(flow("apple"), principal: principal, now: now))
        XCTAssertEqual(allowedBefore?.action, .allow)
        await service.setControls(TrafficControls(blockAllTraffic: true))
        let waiting = await service.decision(for: "waiting", now: now)
        XCTAssertEqual(waiting?.action, .deny)
        XCTAssertEqual(waiting?.reason, "Blocked: Block All Traffic is on")
        let blocked = try decided(await service.evaluate(flow("next", instance: otherID), principal: principal, now: now))
        XCTAssertEqual(blocked?.reason, "Blocked: Block All Traffic is on")
        let previous = await service.decision(for: "apple", now: now)
        XCTAssertEqual(previous?.action, .allow, "decisions already made stay as they were")
        await service.setControls(TrafficControls(blockAllTraffic: false))
        guard case .pending = try await service.evaluate(flow("later", instance: otherID), principal: principal, now: now) else {
            return XCTFail("Prompts come back when the switch is off")
        }
        let stillBlocked = await service.decision(for: "next", now: now)
        XCTAssertEqual(stillBlocked?.action, .deny)
    }

    /// OpenConnection's own processes are not asked about and not blocked by the mode when no rule covers them; imposters are.
    func testOwnConnectionsAreAllowedWhateverTheMode() async throws {
        let exemptions = BlockAllExemptions(identities: [.init(team: "TEAM123456", codeIdentifiers: ["local.openconnection.app"])])
        let service = try await coordinator(controls: TrafficControls(allowApplePrograms: false), exemptions: exemptions)
        func verdict(_ id: String, _ build: (inout Flow) -> Void) async throws -> ServiceDecision? {
            var value = flow(id, instance: otherID)
            value.remoteAddress = "1.1.1.1"
            build(&value)
            if case .pending = try await service.evaluate(value, principal: principal, now: now) { return nil }
            return await service.decision(for: id, now: now)
        }
        let own = try await verdict("own") {
            $0.process.teamIdentifier = "TEAM123456"
            $0.process.codeIdentifier = "local.openconnection.app"
        }
        XCTAssertEqual(own?.action, .allow)
        XCTAssertEqual(own?.reason, TrafficControls.ownTrafficReason)
        let imposter = try await verdict("imposter") {
            $0.process.path = "/Applications/OpenConnection.app/Contents/MacOS/OpenConnection"
            $0.process.codeIdentifier = "local.openconnection.app"
        }
        XCTAssertNotEqual(imposter?.reason, TrafficControls.ownTrafficReason)
    }

    func testBlockAllExemptions() async throws {
        let exemptions = BlockAllExemptions(
            identities: [
                .init(team: "TEAM123456", codeIdentifiers: ["local.openconnection.app", "local.openconnection.cli"]),
                .init(team: "TEAM123456", codeIdentifiers: ["local.openconnection.filter"])
            ],
            service: .init(pid: 4242, pidVersion: 9))
        let service = try await coordinator(controls: TrafficControls(blockAllTraffic: true), exemptions: exemptions)
        func verdict(_ id: String, _ build: (inout Flow) -> Void = { _ in }) async throws -> ServiceDecision? {
            var value = flow(id, instance: otherID)
            build(&value)
            if case .pending = try await service.evaluate(value, principal: principal, now: now) { return nil }
            return await service.decision(for: id, now: now)
        }
        // Loopback, every spelling.
        for (index, address) in ["127.0.0.1", "127.8.9.10", "::1", "::ffff:127.0.0.1"].enumerated() {
            let result = try await verdict("lo\(index)") { $0.remoteAddress = address }
            XCTAssertNotEqual(result?.reason, "Blocked: Block All Traffic is on", address)
        }
        for (index, address) in ["128.0.0.1", "10.0.0.1", "::2", "::ffff:10.0.0.1", "fe80::1", "203.0.113.9"].enumerated() {
            let result = try await verdict("ext\(index)") { $0.remoteAddress = address }
            XCTAssertEqual(result?.reason, "Blocked: Block All Traffic is on", address)
        }
        // The product's processes, recognised by validated signature facts: app, command line tool, filter extension (and so the DNS proxy).
        for (index, code) in ["local.openconnection.app", "local.openconnection.cli", "local.openconnection.filter"].enumerated() {
            let result = try await verdict("own\(index)") {
                $0.process.teamIdentifier = "TEAM123456"
                $0.process.codeIdentifier = code
            }
            XCTAssertNotEqual(result?.reason, "Blocked: Block All Traffic is on", code)
        }
        // Not by a path, not by an identifier without the team, not by the wrong team, not by another identifier.
        let imposters: [(String, (inout Flow) -> Void)] = [
            ("path", { $0.process.path = "/Applications/OpenConnection.app/Contents/MacOS/OpenConnection" }),
            ("identifier only", { $0.process.codeIdentifier = "local.openconnection.app" }),
            (
                "wrong team",
                {
                    $0.process.teamIdentifier = "OTHER00000"
                    $0.process.codeIdentifier = "local.openconnection.app"
                }
            ),
            (
                "other identifier",
                {
                    $0.process.teamIdentifier = "TEAM123456"
                    $0.process.codeIdentifier = "local.openconnection.evil"
                }
            ),
            (
                "exempt app via a third-party helper",
                {
                    $0.process.teamIdentifier = "TEAM123456"
                    $0.process.codeIdentifier = "local.openconnection.app"
                    $0.helper = ProcessIdentity(path: "/tmp/ssh", instanceID: "audit-token:ssh")
                }
            ),
            (
                "third-party app via our helper",
                {
                    $0.helper = ProcessIdentity(
                        path: "/x", codeIdentifier: "local.openconnection.cli", teamIdentifier: "TEAM123456", instanceID: "audit-token:cli")
                }
            )
        ]
        for (index, (name, build)) in imposters.enumerated() {
            let result = try await verdict("imp\(index)", build)
            XCTAssertEqual(result?.reason, "Blocked: Block All Traffic is on", name)
        }
        // The service process itself: matched by pid and pid version, not by claim.
        let selfResult = try await verdict("self") { $0.process.instanceID = syntheticInstanceID(pid: 4242, version: 9) }
        XCTAssertNotEqual(selfResult?.reason, "Blocked: Block All Traffic is on")
        let reused = try await verdict("reused") { $0.process.instanceID = syntheticInstanceID(pid: 4242, version: 10) }
        XCTAssertEqual(reused?.reason, "Blocked: Block All Traffic is on")
        // Both processes exempt: our app via our command line tool is fine.
        let both = try await verdict("both") {
            $0.process.teamIdentifier = "TEAM123456"
            $0.process.codeIdentifier = "local.openconnection.app"
            $0.helper = ProcessIdentity(path: "/x", codeIdentifier: "local.openconnection.cli", teamIdentifier: "TEAM123456", instanceID: "audit-token:cli")
        }
        XCTAssertNotEqual(both?.reason, "Blocked: Block All Traffic is on")
    }

    func testOpenConnectionExemptionsIncludeTheRunningServiceAndTheConfiguredPins() throws {
        let exemptions = BlockAllExemptions.openConnection(
            agentTeam: "AAAAAAAAAA", agentBundleIdentifiers: ["local.openconnection.app", "local.openconnection.cli"], providerTeam: "AAAAAAAAAA",
            providerBundleIdentifier: "local.openconnection.filter")
        XCTAssertEqual(exemptions.identities.count, 2)
        XCTAssertEqual(exemptions.identities[0].codeIdentifiers, ["local.openconnection.app", "local.openconnection.cli"])
        XCTAssertEqual(exemptions.identities[1].codeIdentifiers, ["local.openconnection.filter"])
        let me = try XCTUnwrap(exemptions.service)
        XCTAssertEqual(me.pid, getpid())
        XCTAssertTrue(
            exemptions.exempts(ProcessIdentity(path: "/anything", instanceID: InstanceToken.instanceID(try AuditProcessIdentity.currentProcessAuditToken()))))
    }

    func testBlockAllThroughTheConfigurationService() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow-all", action: .allow)])
        defer { Task { await h.shutdown() } }
        let before = await h.configuration.currentConfiguration()
        let allowed = try await h.coordinator.evaluate(h.manualFlow("one", path: "/tmp/a", instance: "i1"), principal: h.principal)
        XCTAssertEqual(decided(allowed)?.action, .allow)
        let revision = await h.configuration.settings().revision
        let saved = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{"general":{"blockAllTraffic":true}}}"#.utf8)))
        let blocked = try await h.coordinator.evaluate(h.manualFlow("two", path: "/tmp/a", instance: "i1"), principal: h.principal)
        XCTAssertEqual(decided(blocked)?.reason, "Blocked: Block All Traffic is on")
        // Through the provider as well: the test process is not exempt.
        let viaProvider = try await h.admit(h.connectProvider(), address: "198.51.100.30")
        XCTAssertEqual(viaProvider.evaluation.decision?.action, .deny)
        XCTAssertEqual(viaProvider.evaluation.decision?.reason, "Blocked: Block All Traffic is on")
        let after = await h.configuration.currentConfiguration()
        XCTAssertEqual(after.revision, before.revision, "no configuration change")
        XCTAssertEqual(after.configuration.policy.rules.map(\.id), ["allow-all"])
        // The saved setting survives a restart.
        await h.shutdown(keepFiles: true)
        let second = try await ServiceHarness.make(directory: h.directory)
        let controls = await second.coordinator.currentControls()
        XCTAssertTrue(controls.blockAllTraffic)
        XCTAssertTrue(controls.allowApplePrograms)
        let afterRestart = try await second.coordinator.evaluate(second.manualFlow("three", path: "/tmp/a", instance: "i1"), principal: second.principal)
        XCTAssertEqual(decided(afterRestart)?.reason, "Blocked: Block All Traffic is on")
        // Switching it off in the saved settings lets rules decide again.
        _ = try await second.configuration.updateSettings(
            SettingsChange(expectedRevision: saved, data: Data(#"{"schema":1,"settings":{"general":{"blockAllTraffic":false}}}"#.utf8)))
        let reopened = try await second.coordinator.evaluate(second.manualFlow("four", path: "/tmp/a", instance: "i1"), principal: second.principal)
        XCTAssertEqual(decided(reopened)?.ruleID, "allow-all")
        await second.shutdown()
    }

    func testBlockAllDeniesWaitingPromptsWhenTheSettingIsSaved() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        guard case .pending = try await h.coordinator.evaluate(h.manualFlow("wait", path: "/tmp/a", instance: "i1"), principal: h.principal) else {
            return XCTFail("Expected a prompt")
        }
        let revision = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: revision, data: Data(#"{"settings":{"general":{"blockAllTraffic":true}}}"#.utf8)))
        let waiting = await h.coordinator.decision(for: "wait")
        XCTAssertEqual(waiting?.action, .deny)
        XCTAssertEqual(waiting?.reason, "Blocked: Block All Traffic is on")
        let pending = await h.coordinator.pendingCount
        XCTAssertEqual(pending, 0)
    }

    // MARK: process ancestry

    func testPromptCarriesTheSocketOwnersAncestry() async throws {
        let chain = [
            ProcessAncestor(pid: 300, path: "/bin/zsh"), ProcessAncestor(pid: 200, path: "/Applications/Terminal.app/Contents/MacOS/Terminal"),
            ProcessAncestor(pid: 1, path: "/sbin/launchd")
        ]
        let helperChain = [ProcessAncestor(pid: 1, path: "/sbin/launchd")]
        let service = try await coordinator(
            controls: TrafficControls(allowApplePrograms: false), ancestry: ScriptedAncestry(chains: [otherID: chain, helperID: helperChain]))
        guard case .pending(let prompt) = try await service.evaluate(flow("p1", instance: otherID), principal: principal, now: now) else { return XCTFail() }
        XCTAssertEqual(prompt.ancestry, chain)
        // With a helper, the helper is the socket owner.
        var viaHelper = flow("p2", instance: otherID)
        viaHelper.helper = ProcessIdentity(path: "/usr/libexec/helper", instanceID: helperID)
        guard case .pending(let helperPrompt) = try await service.evaluate(viaHelper, principal: principal, now: now) else { return XCTFail() }
        XCTAssertEqual(helperPrompt.ancestry, helperChain)
        // A process nobody can walk gives nil, and the prompt still works.
        guard case .pending(let unknown) = try await service.evaluate(flow("p3", instance: "audit-token:unknown"), principal: principal, now: now) else {
            return XCTFail()
        }
        XCTAssertNil(unknown.ancestry)
        // The list the app reads, and a repeated admission, carry the same chain.
        let listed = await service.outstandingPrompts(for: principal, now: now)
        XCTAssertEqual(listed.first { $0.flow.id == "p1" }?.ancestry, chain)
        guard case .pending(let repeated) = try await service.evaluate(flow("p1", instance: otherID), principal: principal, now: now) else { return XCTFail() }
        XCTAssertEqual(repeated.ancestry, chain)
    }

    func testAncestryIsGatheredOnlyForPrompts() async throws {
        final class Counting: ProcessAncestryProviding, @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func ancestors(ofInstanceID instanceID: String) -> [ProcessAncestor]? {
                lock.lock()
                count += 1
                lock.unlock()
                return nil
            }
            var calls: Int {
                lock.lock()
                defer { lock.unlock() }
                return count
            }
        }
        let counting = Counting()
        let service = try await coordinator(Policy(rules: [Rule(id: "allow", action: .allow)]), ancestry: counting)
        _ = try await service.evaluate(flow("a", instance: otherID), principal: principal, now: now)
        XCTAssertEqual(counting.calls, 0)
    }

    func testAncestryWireFieldIsOptionalForOlderPeers() async throws {
        let chain = [ProcessAncestor(pid: 300, path: "/bin/zsh"), ProcessAncestor(pid: 1, path: nil)]
        let service = try await coordinator(controls: TrafficControls(allowApplePrograms: false), ancestry: ScriptedAncestry(chains: [otherID: chain]))
        guard case .pending(let prompt) = try await service.evaluate(flow("w", instance: otherID), principal: principal, now: now) else { return XCTFail() }
        let data = try WireCoding.encoder.encode(prompt)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let wire = try XCTUnwrap(object["ancestry"] as? [[String: Any]])
        XCTAssertEqual(wire.map { $0["pid"] as? Int }, [300, 1])
        XCTAssertEqual(wire.first?["path"] as? String, "/bin/zsh")
        XCTAssertNil(wire.last?["path"])
        XCTAssertEqual(try WireCoding.decoder.decode(Prompt.self, from: data).ancestry, chain)
        // A prompt from an older service has no such key and still decodes.
        var legacy = object
        legacy.removeValue(forKey: "ancestry")
        let old = try WireCoding.decoder.decode(Prompt.self, from: try JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.ancestry)
        XCTAssertEqual(old.token, prompt.token)
    }

    func testKernelAncestryWalk() {
        func entry(_ path: String, _ parent: Int32) -> ProcessAncestryClassifier.Entry { .init(path: path, parent: parent) }
        let table: [Int32: ProcessAncestryClassifier.Entry] = [
            500: entry("/usr/bin/curl", 400), 400: entry("/bin/zsh", 300), 300: entry("/Applications/Terminal.app/Contents/MacOS/Terminal", 1),
            1: entry("/sbin/launchd", 0)
        ]
        let walker = KernelProcessAncestry(lookup: { table[$0] }, isCurrent: { _ in true })
        XCTAssertEqual(
            walker.ancestors(ofInstanceID: syntheticInstanceID(pid: 500)),
            [
                ProcessAncestor(pid: 400, path: "/bin/zsh"), ProcessAncestor(pid: 300, path: "/Applications/Terminal.app/Contents/MacOS/Terminal"),
                ProcessAncestor(pid: 1, path: "/sbin/launchd")
            ])
        // A direct child of launchd: the chain is launchd alone. launchd unreadable (not root): still listed, without a path.
        XCTAssertEqual(walker.ancestors(ofInstanceID: syntheticInstanceID(pid: 300)), [ProcessAncestor(pid: 1, path: "/sbin/launchd")])
        let unreadable = KernelProcessAncestry(lookup: { $0 == 1 ? nil : table[$0] }, isCurrent: { _ in true })
        XCTAssertEqual(unreadable.ancestors(ofInstanceID: syntheticInstanceID(pid: 300)), [ProcessAncestor(pid: 1, path: nil)])
        // A parent that vanished ends the chain where it is.
        let broken = KernelProcessAncestry(lookup: { $0 == 300 ? nil : table[$0] }, isCurrent: { _ in true })
        XCTAssertEqual(broken.ancestors(ofInstanceID: syntheticInstanceID(pid: 500))?.map(\.pid), [400])
        // The starting process itself unknown, ended or not a token: nil.
        XCTAssertNil(walker.ancestors(ofInstanceID: syntheticInstanceID(pid: 999)))
        XCTAssertNil(KernelProcessAncestry(lookup: { table[$0] }, isCurrent: { _ in false }).ancestors(ofInstanceID: syntheticInstanceID(pid: 500)))
        XCTAssertNil(walker.ancestors(ofInstanceID: "instance-A"))
        XCTAssertNil(walker.ancestors(ofInstanceID: ""))
    }

    func testKernelAncestryStopsAtEightLevelsAndAtLoops() {
        let deep: [Int32: ProcessAncestryClassifier.Entry] = Dictionary(
            uniqueKeysWithValues: (Int32(100)...Int32(130)).map { ($0, .init(path: "/p\($0)", parent: $0 + 1)) })
        let walker = KernelProcessAncestry(lookup: { deep[$0] }, isCurrent: { _ in true })
        let chain = walker.ancestors(ofInstanceID: syntheticInstanceID(pid: 100))
        XCTAssertEqual(chain?.count, 8)
        XCTAssertEqual(chain?.first?.pid, 101)
        XCTAssertEqual(chain?.last?.pid, 108)
        let loop: [Int32: ProcessAncestryClassifier.Entry] = [
            10: .init(path: "/a", parent: 11), 11: .init(path: "/b", parent: 12), 12: .init(path: "/c", parent: 11)
        ]
        XCTAssertEqual(
            KernelProcessAncestry(lookup: { loop[$0] }, isCurrent: { _ in true }).ancestors(ofInstanceID: syntheticInstanceID(pid: 10))?.map(\.pid), [11, 12])
        // Exactly eight with launchd as the eighth is kept.
        let eight: [Int32: ProcessAncestryClassifier.Entry] = Dictionary(
            uniqueKeysWithValues: [(Int32(1), .init(path: "/sbin/launchd", parent: 0))]
                + (Int32(2)...Int32(9)).map { ($0, .init(path: "/p\($0)", parent: $0 == 2 ? 1 : $0 - 1)) })
        XCTAssertEqual(
            KernelProcessAncestry(lookup: { eight[$0] }, isCurrent: { _ in true }).ancestors(ofInstanceID: syntheticInstanceID(pid: 9))?.map(\.pid),
            [8, 7, 6, 5, 4, 3, 2, 1])
    }

    func testKernelAncestryOfThisProcessIsReal() throws {
        let instance = InstanceToken.instanceID(try AuditProcessIdentity.currentProcessAuditToken())
        let chain = try XCTUnwrap(
            KernelProcessAncestry(liveness: AuditTokenLiveness(codeSigning: SecurityCodeSigning.shared)).ancestors(ofInstanceID: instance))
        XCTAssertEqual(chain.first?.pid, getppid())
        XCTAssertLessThanOrEqual(chain.count, KernelProcessAncestry.maximumLevels)
        XCTAssertTrue(chain.allSatisfy { $0.pid > 0 })
        if chain.count < KernelProcessAncestry.maximumLevels { XCTAssertEqual(chain.last?.pid, 1) }
        XCTAssertNotNil(chain.first?.path, "the parent of a test runner is readable by the same user")
    }
}
