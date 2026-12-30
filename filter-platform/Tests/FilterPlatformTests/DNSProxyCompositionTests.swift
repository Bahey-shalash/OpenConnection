import DNSResolver
import Foundation
import PolicyWire
import PortsTestSupport
import Synchronization
import Testing

@testable import DNSProxyCore

/// The proxy one start builds (SRP-PLAT-04), with a service channel: attribution only with the setting, and telemetry, blocking and
/// the profile poll whenever the channel exists. `DNSProxyProviderTests` pins the start without a channel through the provider.
struct DNSProxyCompositionTests {
    private final class Channel: DNSServiceChannel {
        func record(_ observation: DNSExchangeObservation) async -> Bool { true }
        func currentState() async throws -> DNSServiceState { DNSServiceState(activeProfile: nil) }
        func nextState(after stateID: String) async throws -> DNSServiceState { throw DNSRoutingError.noSystemResolver }
        let reported = Mutex<String?>(nil)
        func sendMetrics(_ report: DNSMetricsReport) async -> DNSTelemetryAck? {
            reported.withLock { $0 = report.settingsFingerprint }
            return nil
        }
        func sendLogEntries(_ batch: DNSLogBatch) async -> DNSTelemetryAck? { nil }
        func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] { [] }
    }
    private func settings(recordAttribution: Bool) throws -> DNSProxySettings {
        var settings = DNSProxySettings(source: .explicit(primary: try ResolverEndpoint(kind: .udp, host: "192.0.2.53"), secondary: nil))
        settings.recordAttribution = recordAttribution
        settings.activeProfile = "home"
        return settings
    }

    @Test("a channel brings telemetry, blocking and the profile poll, and attribution follows the setting")
    func aChannelBringsTelemetryBlockingAndTheProfilePollAndAttributionFollowsTheSetting() throws {
        let channel = Channel()
        for record in [true, false] {
            let graph = DNSProxyComposition.make(
                settings: try settings(recordAttribution: record), channel: channel, systemResolvers: nil, clock: ManualClock())
            #expect((graph.engine.handler.sink != nil) == record)
            #expect(graph.engine.handler.telemetry != nil)
            #expect(graph.engine.handler.blocker != nil)
            #expect(graph.watcher != nil)
            #expect(graph.reporter != nil)
            #expect(graph.engine.handler.upstream as? DNSRoutedUpstream === graph.router)
            #expect(graph.router.activeProfile == "home")
        }
    }

    @Test("the reporter names the settings the proxy was built from")
    func theReporterNamesTheSettingsTheProxyWasBuiltFrom() async throws {
        let channel = Channel()
        let settings = try settings(recordAttribution: true)
        let graph = DNSProxyComposition.make(settings: settings, channel: channel, systemResolvers: nil, clock: ManualClock())
        await graph.reporter?.tick()
        #expect(channel.reported.withLock { $0 } == settings.fingerprint)
    }

    @Test("without a channel nothing talks to the service")
    func withoutAChannelNothingTalksToTheService() throws {
        let graph = DNSProxyComposition.make(settings: try settings(recordAttribution: true), channel: nil, systemResolvers: nil, clock: ManualClock())
        #expect(graph.engine.handler.sink == nil)
        #expect(graph.engine.handler.telemetry == nil)
        #expect(graph.engine.handler.blocker == nil)
        #expect(graph.watcher == nil)
        #expect(graph.reporter == nil)
    }
}
