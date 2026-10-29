import XCTest
import Foundation
import DNSResolver
import PolicyWire
import PortsTestSupport
@testable import DNSProxyCore

/// The proxy one start builds (SRP-PLAT-04), with a service channel: attribution only with the setting, and telemetry, blocking
/// and the profile poll whenever the channel exists. `DNSProxyStartTests` pins the start without a channel through the provider.
final class DNSProxyCompositionTests: XCTestCase {
    private final class Channel: DNSServiceChannel {
        func record(_ observation: DNSExchangeObservation) async -> Bool { true }
        func currentActiveProfile() async throws -> String? { nil }
        func sendMetrics(_ report: DNSMetricsReport) async -> DNSTelemetryAck? { nil }
        func sendLogEntries(_ batch: DNSLogBatch) async -> DNSTelemetryAck? { nil }
        func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] { [] }
    }
    private func settings(recordAttribution: Bool) throws -> DNSProxySettings {
        var settings = DNSProxySettings(source: .explicit(primary: try ResolverEndpoint(kind: .udp, host: "192.0.2.53"), secondary: nil))
        settings.recordAttribution = recordAttribution
        settings.activeProfile = "home"
        return settings
    }

    func testAChannelBringsTelemetryBlockingAndTheProfilePollAndAttributionFollowsTheSetting() throws {
        let channel = Channel()
        for record in [true, false] {
            let graph = DNSProxyComposition.make(
                settings: try settings(recordAttribution: record), channel: channel, systemResolvers: nil, clock: ManualClock())
            XCTAssertEqual(graph.engine.handler.sink != nil, record)
            XCTAssertNotNil(graph.engine.handler.telemetry)
            XCTAssertNotNil(graph.engine.handler.blocker)
            XCTAssertNotNil(graph.watcher)
            XCTAssertNotNil(graph.reporter)
            XCTAssertTrue(graph.engine.handler.upstream as? DNSRoutedUpstream === graph.router)
            XCTAssertEqual(graph.router.activeProfile, "home")
        }
    }

    func testWithoutAChannelNothingTalksToTheService() throws {
        let graph = DNSProxyComposition.make(settings: try settings(recordAttribution: true), channel: nil, systemResolvers: nil, clock: ManualClock())
        XCTAssertNil(graph.engine.handler.sink)
        XCTAssertNil(graph.engine.handler.telemetry)
        XCTAssertNil(graph.engine.handler.blocker)
        XCTAssertNil(graph.watcher)
        XCTAssertNil(graph.reporter)
    }
}
