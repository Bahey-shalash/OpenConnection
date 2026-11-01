import AgentClient
import PolicyCore
import PolicyWire
import PortsTestSupport
@testable import OpenConnectionKit
import Foundation
import Testing
import SharedTestSupport

/// A real `AgentClient` handed to the graph: its connection to a Mach service that does not exist goes through real XPC.
@Suite(.tags(.integration))
@MainActor struct AppGraphServiceClientIntegrationTests {
    @Test("a client reaches every consumer and losing it clears them")
    func clientReachesEveryConsumerAndLosingItClearsThem() async throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        let configuration = try AgentServiceConfiguration(
            serviceName: "local.openconnection.test.no-such-service", peerPin: .developer(team: "ABCDE12345", bundleIdentifier: "test.no-such-service"),
            privileged: false)
        let client = try AgentClient(configuration: configuration)
        model.service.onClient?(client)
        #expect(model.monitor.feed.trafficSource != nil)
        #expect(model.monitor.geo.source != nil)
        #expect(model.dns.source != nil)
        await until("the failed attach reported and the simulation refreshed") {
            model.store.syncMessage != nil && model.simulation.notice.hasPrefix("Evaluated")
        }
        #expect(!model.store.isRemote, "a service that cannot be read leaves the local configuration in place")
        model.service.onClient?(nil)
        #expect(model.monitor.feed.trafficSource == nil)
        #expect(model.monitor.geo.source == nil)
        #expect(model.dns.source == nil)
        client.disconnect()
    }
}
