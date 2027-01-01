import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import DNSResolver
import SharedTestSupport
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// The DNS proxy's sink against the service over the real code-pinned XPC boundary: attribution, the active profile, the stored
/// settings, the block check and telemetry. It is an integration suite because it needs the real machine: anonymous XPC listeners, the
/// process's own audit token and code signature, and the service's real attribution cache and hubs behind the listener. The tests of
/// the sink's envelope and defaults, which need no service, are in `XPCDNSObservationSinkTests`.
///
/// A sink whose service answers runs on a `ManualClock`: on a busy Mac a round trip may take longer than any deadline, and a test would then see
/// the deadline instead of the answer. An answer that got lost is a wait without end, which the time limit reports. Real time remains where
/// the service is gone or the wrong one, because the connection to it ends on its own: the "fails fast" and "wrong pin" tests.
@Suite(.tags(.integration), .timeLimit(.minutes(1)))
struct XPCDNSObservationSinkIntegrationTests {
    struct SinkRig {
        let token: Data
        let identity: ResolvedProcessIdentity
        let pin: PeerCodePin
        let service: DNSAttributionService
        let listener: AuthenticatedProviderListener
    }
    private func rig() throws -> SinkRig {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        let service = DNSAttributionService(cache: try DNSHostnameCache(), networkID: "test")
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])), dns: service)
        listener.activate()
        return SinkRig(token: token, identity: identity, pin: pin, service: service, listener: listener)
    }
    private func observation(_ rig: SinkRig, host: String = "sink.example", resolver: ResolverEndpoint = testResolver) -> DNSExchangeObservation {
        let query = DNS.query(host)
        return DNSExchangeObservation(appAuditToken: rig.token, query: query, response: DNS.response(to: query, answers: [DNS.a(host, 77)]), resolver: resolver)
    }

    @Test("an exchange crosses the code-pinned XPC boundary into the service cache")
    func exchangeCrossesTheCodePinnedXPCBoundaryIntoTheServiceCache() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: ManualClock())
        defer { sink.invalidate() }
        let accepted = await sink.record(observation(rig))
        #expect(accepted)
        let names = await rig.service.verifiedHostnames(
            forAddress: "192.0.2.77", processInstanceID: rig.identity.subject.instanceID, userID: rig.identity.subject.effectiveUserID)
        #expect(names == ["sink.example"])
    }

    @Test("a wrong service pin is rejected and nothing is recorded")
    func wrongServicePinIsRejectedAndNothingIsRecorded() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: wrong, requestTimeout: 1)
        defer { sink.invalidate() }
        let accepted = await sink.record(observation(rig))
        #expect(!accepted)
        let names = await rig.service.verifiedHostnames(
            forAddress: "192.0.2.77", processInstanceID: rig.identity.subject.instanceID, userID: rig.identity.subject.effectiveUserID)
        #expect(names == nil)
    }

    @Test("an unavailable service fails fast, then backs off without replaying old observations")
    func unavailableServiceFailsFastThenBacksOffWithoutReplayingOldObservations() async throws {
        let rig = try rig()
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        let sink = XPCDNSObservationSink(endpoint: endpoint, daemonPin: rig.pin, requestTimeout: 0.3)
        defer { sink.invalidate() }
        let started = Date()
        let first = await sink.record(observation(rig))
        #expect(!first)
        #expect(Date().timeIntervalSince(started) < 2)
        let second = await sink.record(observation(rig))
        #expect(!second, "retry backoff must keep a dead service from stalling every lookup")
    }

    /// The pauses of the filter's bridge (`ReconnectBackoff`), up to two seconds: at once first, so that names are blocked again as soon as a
    /// restarted service listens.
    @Test("the sink connects again at once after a loss, then after growing pauses")
    func theSinkConnectsAgainAtOnceThenAfterGrowingPauses() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let refusing = ScriptedProviderService(ready: false)
        let clock = ManualClock()
        let sink = XPCDNSObservationSink(endpoint: refusing.endpoint, daemonPin: rig.pin, clock: clock)
        defer { sink.invalidate() }
        #expect(await sink.connectionAfterHandshake() == nil)
        for (index, pause) in [0, 0.25, 0.5, 1, 2, 2].enumerated() {
            if pause > 0 {
                clock.advance(by: pause / 2)
                #expect(await sink.connectionAfterHandshake() == nil)
                #expect(refusing.connectionCount == index + 1, "no attempt within \(pause) s")
                clock.advance(by: pause / 2)
            }
            #expect(await sink.connectionAfterHandshake() == nil)
            #expect(refusing.connectionCount == index + 2, "an attempt after \(pause) s")
        }
    }

    @Test("the service rejects forged responses so the sink reports failure")
    func serviceRejectsForgedResponsesSoSinkReportsFailure() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: ManualClock())
        defer { sink.invalidate() }
        var forged = observation(rig)
        var response = forged.response
        response[0] ^= 0xFF
        forged = DNSExchangeObservation(appAuditToken: forged.appAuditToken, query: forged.query, response: response, resolver: forged.resolver)
        let accepted = await sink.record(forged)
        #expect(!accepted)
    }
}
