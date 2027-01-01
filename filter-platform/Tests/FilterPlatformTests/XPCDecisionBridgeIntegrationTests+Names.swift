import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// Found in the test VM: after a crash of the service a waiting connection was asked about by its bare address, so "Allow" for the site left it hanging.
extension XPCDecisionBridgeIntegrationTests {
    private func lookup(_ host: String) -> DNSExchangeObservation {
        let query = DNS.query(host)
        return DNSExchangeObservation(appAuditToken: token, query: query, response: DNS.response(to: query, answers: [DNS.a(host, 77)]), resolver: testResolver)
    }

    @Test("a service that starts anew knows the name of a connection that waited", .timeLimit(.minutes(1)))
    func aNewServiceLearnsTheNames() async throws {
        let answers = RecentAnswers()
        // The proxy's lookup, while no service listens: only the sink's own deadline ends it.
        let gone = NSXPCListener.anonymous()
        let endpoint = gone.endpoint
        gone.invalidate()
        let sink = XPCDNSObservationSink(endpoint: endpoint, daemonPin: pin, answers: answers)
        defer { sink.invalidate() }
        #expect(await sink.record(lookup("www.example")) == false)
        let names = DNSAttributionService(cache: try DNSHostnameCache())
        let policy = Policy(rules: [Rule(id: "site", action: .allow, destination: Destination(.host, "www.example"))])
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: policy), dns: names)
        listener.activate()
        defer { listener.invalidate() }
        let clock = ManualClock()
        let bridge = try XPCDecisionBridge(endpoint: listener.listener.endpoint, daemonPin: pin, clock: clock, answers: answers)
        defer { bridge.stop() }
        try await start(bridge)
        #expect(await decide(bridge, claimedFlow(token, host: "192.0.2.77")) == .allow)
    }

    /// After a restart of the service the DNS proxy waits up to two seconds between its attempts. The filter was connected already, and the
    /// connections of that time were asked about by their bare address.
    @Test("the filter tells the service what the proxy cannot", .timeLimit(.minutes(1)))
    func theFilterTellsTheServiceWhatTheProxyCannot() async throws {
        let answers = RecentAnswers()
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        let clock = ManualClock()
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock, answers: answers)
        defer { bridge.stop() }
        try await start(bridge)
        let refusing = ScriptedProviderService(ready: false)
        defer { refusing.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: refusing.endpoint, daemonPin: pin, clock: clock, answers: answers)
        defer { sink.invalidate() }
        #expect(await sink.record(lookup("www.example")) == false)
        await until("the answer arrives through the filter") { service.observations.count == 1 }
    }

    @Test("a lookup is as old as the time that passed, whatever was done to the clock", .timeLimit(.minutes(1)), arguments: [-86_400, 200_000])
    func theAgeOfALookup(correction: TimeInterval) async throws {
        let answers = RecentAnswers()
        let clock = ManualClock()
        let refusing = ScriptedProviderService(ready: false)
        defer { refusing.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: refusing.endpoint, daemonPin: pin, clock: clock, answers: answers)
        defer { sink.invalidate() }
        #expect(await sink.record(lookup("www.example")) == false)
        clock.sleepMac(for: 60)
        clock.setWallClock(to: clock.now().addingTimeInterval(correction))
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock, answers: answers)
        defer { bridge.stop() }
        try await start(bridge)
        let told = try service.observations.map { try WireCoding.decoder.decode(DNSObservationEnvelope.self, from: $0) }
        #expect(told.map(\.secondsAgo) == [60])
    }

    @Test("a service that does not take the names is asked about connections all the same", .timeLimit(.minutes(1)))
    func namesDoNotHoldUpConnections() async throws {
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        service.takesNames = false
        let answers = RecentAnswers()
        let clock = ManualClock()
        for host in ["a.example", "b.example"] { answers.keep(try #require(XPCDNSObservationSink.envelope(lookup(host))), at: clock.elapsed()) }
        let bridge = try XPCDecisionBridge(endpoint: service.endpoint, daemonPin: pin, clock: clock, answers: answers)
        defer { bridge.stop() }
        async let started: Void = start(bridge)
        await until("the names arrive, before any connection") { service.observations.count == 2 }
        clock.advance(by: XPCDecisionBridge.tellingDuration)
        try await started
    }
}
