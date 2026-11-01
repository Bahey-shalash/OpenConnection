import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// The socket owner's process ancestry on a prompt.
extension PolicyCoordinatorTests {
    func controlsFlow(
        _ id: String = "f1", instance: String? = nil, path: String = "/usr/bin/curl", address: String = "203.0.113.9", direction: Direction = .outgoing
    )
        -> Flow
    {
        var result = Flow(
            id: id, process: ProcessIdentity(path: path, instanceID: instance ?? appleID), userID: 501, direction: direction, transport: .tcp,
            remoteAddress: address, remotePort: 443, timestamp: now)
        result.loginSessionID = "session-A"
        return result
    }

    func controlsCoordinator(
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

    @Test("a prompt carries the socket owner's ancestry")
    func promptCarriesTheSocketOwnersAncestry() async throws {
        let chain = [
            ProcessAncestor(pid: 300, path: "/bin/zsh"), ProcessAncestor(pid: 200, path: "/Applications/Terminal.app/Contents/MacOS/Terminal"),
            ProcessAncestor(pid: 1, path: "/sbin/launchd")
        ]
        let helperChain = [ProcessAncestor(pid: 1, path: "/sbin/launchd")]
        let service = try await controlsCoordinator(
            controls: TrafficControls(allowApplePrograms: false), ancestry: ScriptedAncestry(chains: [otherID: chain, helperID: helperChain]))
        guard case .pending(let prompt) = try await service.evaluate(controlsFlow("p1", instance: otherID), principal: principal) else {
            Issue.record("failed")
            return
        }
        #expect(prompt.ancestry == chain)
        // With a helper, the helper is the socket owner.
        var viaHelper = controlsFlow("p2", instance: otherID)
        viaHelper.helper = ProcessIdentity(path: "/usr/libexec/helper", instanceID: helperID)
        guard case .pending(let helperPrompt) = try await service.evaluate(viaHelper, principal: principal) else {
            Issue.record("failed")
            return
        }
        #expect(helperPrompt.ancestry == helperChain)
        // A process nobody can walk gives nil, and the prompt still works.
        guard case .pending(let unknown) = try await service.evaluate(controlsFlow("p3", instance: "audit-token:unknown"), principal: principal) else {
            Issue.record("failed")
            return
        }
        #expect(unknown.ancestry == nil)
        // The list the app reads, and a repeated admission, carry the same chain.
        let listed = await service.outstandingPrompts(for: principal)
        #expect(listed.first { $0.flow.id == "p1" }?.ancestry == chain)
        guard case .pending(let repeated) = try await service.evaluate(controlsFlow("p1", instance: otherID), principal: principal) else {
            Issue.record("failed")
            return
        }
        #expect(repeated.ancestry == chain)
    }

    @Test("ancestry is gathered only for prompts")
    func ancestryIsGatheredOnlyForPrompts() async throws {
        final class Counting: ProcessAncestryProviding, @unchecked Sendable {
            let lock = NSLock()
            var count = 0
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
        let service = try await controlsCoordinator(Policy(rules: [Rule(id: "allow", action: .allow)]), ancestry: counting)
        _ = try await service.evaluate(controlsFlow("a", instance: otherID), principal: principal)
        #expect(counting.calls == 0)
    }

    @Test("ancestry wire field is optional for older peers")
    func ancestryWireFieldIsOptionalForOlderPeers() async throws {
        let chain = [ProcessAncestor(pid: 300, path: "/bin/zsh"), ProcessAncestor(pid: 1, path: nil)]
        let service = try await controlsCoordinator(controls: TrafficControls(allowApplePrograms: false), ancestry: ScriptedAncestry(chains: [otherID: chain]))
        guard case .pending(let prompt) = try await service.evaluate(controlsFlow("w", instance: otherID), principal: principal) else {
            Issue.record("failed")
            return
        }
        let data = try WireCoding.encoder.encode(prompt)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let wire = try #require(object["ancestry"] as? [[String: Any]])
        #expect(wire.map { $0["pid"] as? Int } == [300, 1])
        #expect((wire.first?["path"] as? String) == "/bin/zsh")
        #expect(wire.last?["path"] == nil)
        #expect(try WireCoding.decoder.decode(Prompt.self, from: data).ancestry == chain)
        // A prompt from an older service has no such key and still decodes.
        var legacy = object
        legacy.removeValue(forKey: "ancestry")
        let old = try WireCoding.decoder.decode(Prompt.self, from: try JSONSerialization.data(withJSONObject: legacy))
        #expect(old.ancestry == nil)
        #expect(old.token == prompt.token)
    }
}
