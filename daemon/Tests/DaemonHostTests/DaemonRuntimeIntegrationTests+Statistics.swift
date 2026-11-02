import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import Testing
import TrafficStats
import TrafficStatsTestSupport

@testable import DaemonHost

/// The statistics anti-rollback through the running host.
extension DaemonRuntimeIntegrationTests {
    @Test("restored older statistics are surfaced in the host status and the host keeps running")
    func restoredOlderStatisticsAreSurfacedInTheHostStatusAndTheHostKeepsRunning() async throws {
        let counter = InMemoryGenerationCounter()  // stands in for the Keychain item: outside the data directory
        let allow = Rule(id: "allow-all", action: .allow)
        let h = try await host(rules: [allow], counter: counter)
        func admit(_ id: String) async throws {
            var flow = Flow(
                id: id, process: ProcessIdentity(path: "/usr/bin/curl"), userID: geteuid(), direction: .outgoing, transport: .tcp,
                remoteAddress: "198.51.100.9", remotePort: 443, timestamp: h.clock.now)
            flow.loginSessionID = "s"
            _ = try await h.runtime.policy.evaluate(flow, principal: AgentPrincipal(userID: geteuid(), sessionID: "s"))
        }
        try await admit("one")
        await h.runtime.traffic.drain()
        let trafficPath = URL(fileURLWithPath: h.settings.resolvedTrafficStatsPath)
        let backup = h.folder.appendingPathComponent("traffic-backup")
        try FileManager.default.copyItem(at: trafficPath, to: backup)
        try await admit("two")
        await h.runtime.traffic.drain()
        let healthy = await h.runtime.status()
        #expect(healthy.statistics.state == .ok)
        try await h.runtime.stop()
        // A restore of the whole statistics directory, counter file included.
        try FileManager.default.removeItem(at: trafficPath)
        try FileManager.default.copyItem(at: backup, to: trafficPath)
        let restarted = try await host(rules: [allow], existing: h, counter: counter)
        let status = await restarted.runtime.status()
        #expect(status.statistics.state == .rollbackDetected)
        #expect(status.listenersActive, "the filter service still runs")
        let agent = try connect(restarted)
        defer { agent.invalidate() }
        let reported = try await agentCall(TrafficStoreStatus.self, agent) { $0.trafficStatus(withReply: $1) }
        #expect(reported.state == .rollbackDetected)
        await #expect(throws: ServiceReplyError.invalid("statistics-rollback-detected"), "Answered from a rolled-back store") {
            _ = try await agentCall([TrafficConnectionRow].self, agent) { proxy, reply in
                proxy.trafficConnections(payload: try! WireCoding.encoder.encode(TrafficConnectionsQuery()), withReply: reply)
            }
        }
        try await restarted.runtime.traffic.acceptRollback()
        let accepted = await restarted.runtime.status()
        #expect(accepted.statistics.state == .ok)
        try await restarted.runtime.stop()
    }
}
