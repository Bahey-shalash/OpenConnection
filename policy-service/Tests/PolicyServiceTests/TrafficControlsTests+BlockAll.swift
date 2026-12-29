import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

extension TrafficControlsTests {
    @Test("Block All denies everything without prompts and without storing rules")
    func blockAllDeniesEverythingWithoutPromptsAndWithoutStoringRules() async throws {
        let recorder = DecisionRecorder()
        let rules = [Rule(id: "allow-all", action: .allow)]
        let service = try await coordinator(Policy(rules: rules, mode: .silentAllow), controls: TrafficControls(blockAllTraffic: true), recorder: recorder)
        for (index, direction) in [Direction.outgoing, .incoming].enumerated() {
            let result = try decided(await service.evaluate(flow("b\(index)", instance: otherID, direction: direction), principal: principal))
            #expect(result?.action == .deny)
            #expect(result?.reason == "Blocked: Block All Traffic is on")
            #expect(result?.ruleID == nil)
        }
        // Apple programs do not get through either, and a repeated flow keeps its decision.
        let verdict6 = try decided(await service.evaluate(flow("apple"), principal: principal))
        #expect(verdict6?.reason == "Blocked: Block All Traffic is on")
        let verdict7 = try decided(await service.evaluate(flow("apple"), principal: principal))
        #expect(verdict7?.action == .deny)
        let pending = await service.pendingCount
        #expect(pending == 0)
        #expect(recorder.events.count == 3)
        #expect(recorder.events.allSatisfy { $0.decision.action == .deny && $0.source == .policy })
        // The filter being off does not open the switch either.
        let off = try await coordinator(Policy(rules: [], filterEnabled: false), controls: TrafficControls(blockAllTraffic: true))
        let verdict8 = try decided(await off.evaluate(flow("z", instance: otherID), principal: principal))
        #expect(verdict8?.action == .deny)
    }

    /// The app's main switch: it was saved and shown, but the engine never read it, so "Not Filtering" still filtered.
    @Test("with the filter switched off everything passes, waiting prompts too, and switching it on brings the rules back")
    func theFilterSwitchLetsEverythingThrough() async throws {
        let off = TrafficControls(ServiceSettings(json: Data(#"{"settings":{"general":{"filterEnabled":false}}}"#.utf8)))
        let deny = Rule(id: "deny", action: .deny, destination: Destination(.ip, "203.0.113.9"))
        let service = try await coordinator(Policy(rules: [deny]))
        #expect(try decided(await service.evaluate(flow("before"), principal: principal))?.action == .deny)
        _ = try await service.evaluate(flow("waiting", instance: otherID, address: "203.0.113.10"), principal: principal)
        await service.setControls(off)
        #expect(await service.decision(for: "waiting")?.action == .allow)
        let passed = try decided(await service.evaluate(flow("after"), principal: principal))
        #expect(passed?.action == .allow && passed?.ruleID == nil)
        #expect(passed?.policyEvidence?.selectionStatus == .filterDisabled)
        await service.setControls(TrafficControls(blockAllTraffic: true, filterEnabled: false))
        #expect(try decided(await service.evaluate(flow("blocked"), principal: principal))?.action == .deny, "Block All is the stronger switch")
        await service.setControls(TrafficControls())
        #expect(try decided(await service.evaluate(flow("again"), principal: principal))?.action == .deny)
    }

    @Test("Block All takes effect at once and ends at once")
    func blockAllTakesEffectAtOnceAndEndsAtOnce() async throws {
        let service = try await coordinator()
        _ = try await service.evaluate(flow("waiting", instance: otherID), principal: principal)
        let allowedBefore = try decided(await service.evaluate(flow("apple"), principal: principal))
        #expect(allowedBefore?.action == .allow)
        await service.setControls(TrafficControls(blockAllTraffic: true))
        let waiting = await service.decision(for: "waiting")
        #expect(waiting?.action == .deny)
        #expect(waiting?.reason == "Blocked: Block All Traffic is on")
        let blocked = try decided(await service.evaluate(flow("next", instance: otherID), principal: principal))
        #expect(blocked?.reason == "Blocked: Block All Traffic is on")
        let previous = await service.decision(for: "apple")
        #expect(previous?.action == .allow, "decisions already made stay as they were")
        await service.setControls(TrafficControls(blockAllTraffic: false))
        guard case .pending = try await service.evaluate(flow("later", instance: otherID), principal: principal) else {
            Issue.record("Prompts come back when the switch is off")
            return
        }
        let stillBlocked = await service.decision(for: "next")
        #expect(stillBlocked?.action == .deny)
    }

    @Test("Block All exempts loopback, the product processes and the service itself, and nothing else")
    func blockAllExemptions() async throws {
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
            if case .pending = try await service.evaluate(value, principal: principal) { return nil }
            return await service.decision(for: id)
        }
        // Loopback, every spelling.
        for (index, address) in ["127.0.0.1", "127.8.9.10", "::1", "::ffff:127.0.0.1"].enumerated() {
            let result = try await verdict("lo\(index)") { $0.remoteAddress = address }
            #expect(result?.reason != "Blocked: Block All Traffic is on", "\(address)")
        }
        for (index, address) in ["128.0.0.1", "10.0.0.1", "::2", "::ffff:10.0.0.1", "fe80::1", "203.0.113.9"].enumerated() {
            let result = try await verdict("ext\(index)") { $0.remoteAddress = address }
            #expect(result?.reason == "Blocked: Block All Traffic is on", "\(address)")
        }
        // The product's processes, recognised by validated signature facts: app, command line tool, filter extension (and so the DNS proxy).
        for (index, code) in ["local.openconnection.app", "local.openconnection.cli", "local.openconnection.filter"].enumerated() {
            let result = try await verdict("own\(index)") {
                $0.process.teamIdentifier = "TEAM123456"
                $0.process.codeIdentifier = code
            }
            #expect(result?.reason != "Blocked: Block All Traffic is on", "\(code)")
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
            #expect(result?.reason == "Blocked: Block All Traffic is on", "\(name)")
        }
        // The service process itself: matched by pid and pid version, not by claim.
        let selfResult = try await verdict("self") { $0.process.instanceID = syntheticInstanceID(pid: 4242, version: 9) }
        #expect(selfResult?.reason != "Blocked: Block All Traffic is on")
        let reused = try await verdict("reused") { $0.process.instanceID = syntheticInstanceID(pid: 4242, version: 10) }
        #expect(reused?.reason == "Blocked: Block All Traffic is on")
        // Both processes exempt: our app via our command line tool is fine.
        let both = try await verdict("both") {
            $0.process.teamIdentifier = "TEAM123456"
            $0.process.codeIdentifier = "local.openconnection.app"
            $0.helper = ProcessIdentity(path: "/x", codeIdentifier: "local.openconnection.cli", teamIdentifier: "TEAM123456", instanceID: "audit-token:cli")
        }
        #expect(both?.reason != "Blocked: Block All Traffic is on")
    }
}
