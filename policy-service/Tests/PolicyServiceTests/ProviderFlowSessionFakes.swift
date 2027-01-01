import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// One provider session over a coordinator and the statistics hub on a manual clock, admitting flows of this process.
struct FeedRig {
    let directory: URL
    let clock: ManualClock
    let coordinator: PolicyCoordinator
    let hub: TrafficStatsHub?
    let verifier: FilterVerifier
    let session: ProviderFlowSession
    let user: UInt32

    static func make(scratch: ScratchFolder, rules: [Rule] = [], mode: OperationMode = .silentAllow, hub withHub: Bool = true, damaged: Bool = false)
        throws -> FeedRig
    {
        let directory = try scratch.privateDirectory()
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let traffic = directory.appendingPathComponent("traffic")
        if damaged {
            try FileManager.default.createDirectory(at: traffic, withIntermediateDirectories: true)
            try Data("not a store".utf8).write(to: traffic.appendingPathComponent("traffic.snapshot"))
        }
        let hub = withHub ? try TrafficStatsHub(directory: traffic, key: SymmetricKey(data: Data(repeating: 3, count: 32)), durable: false, clock: clock) : nil
        let coordinator = try PolicyCoordinator(policy: Policy(rules: rules, mode: mode), clock: clock, observer: hub)
        let verifier = FilterVerifier()
        verifier.setEnabled(true)
        let session = ProviderFlowSession(admission: coordinator, flowResolver: .ownProcess, traffic: hub, verifier: verifier)
        let user = try AuditProcessIdentity.inspectToken(AuditProcessIdentity.currentProcessAuditToken()).effectiveUserID
        return FeedRig(directory: directory, clock: clock, coordinator: coordinator, hub: hub, verifier: verifier, session: session, user: user)
    }

    func admit(
        _ id: UUID, asserted: String? = nil, running: RunningFlow? = nil, over other: ProviderFlowSession? = nil,
        address: String = "203.0.113.10"
    ) async throws {
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: try AuditProcessIdentity.currentProcessAuditToken(), direction: .outgoing, transport: .udp,
            remoteAddress: address, remotePort: 443, assertedHostname: asserted, observedAt: clock.now(), running: running)
        _ = try await (other ?? session).evaluate(envelope)
    }

    func report(
        _ id: UUID, _ disposition: Action = .allow, sequence: UInt64, sent: UInt64, received: UInt64, closed: Bool = false,
        over other: ProviderFlowSession? = nil
    ) async throws {
        let observation = TrafficObservation(sequence: sequence, observedAt: clock.now(), sent: sent, received: received, closed: closed)
        try await (other ?? session).report(ProviderReport(flowID: id, disposition: disposition, observation: observation))
    }

    func rows() async throws -> [ConnectionSummary] {
        try await #require(hub).wholeHistory()?.connections(limit: 100, scope: .user(user)) ?? []
    }
}
