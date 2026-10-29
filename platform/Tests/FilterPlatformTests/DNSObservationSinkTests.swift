import XCTest
import Foundation
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform
import PolicyWire

final class DNSObservationSinkTests: XCTestCase {
    private struct Rig {
        let token: Data
        let identity: ResolvedProcessIdentity
        let pin: PeerCodePin
        let service: DNSAttributionService
        let listener: AuthenticatedProviderListener
    }
    private func rig() throws -> Rig {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let service = DNSAttributionService(cache: try DNSHostnameCache(), networkID: "test")
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])), dns: service)
        listener.activate()
        return Rig(token: token, identity: identity, pin: pin, service: service, listener: listener)
    }
    private func observation(_ rig: Rig, host: String = "sink.example", resolver: ResolverEndpoint = testResolver) -> DNSExchangeObservation {
        let query = DNS.query(host)
        return DNSExchangeObservation(appAuditToken: rig.token, query: query, response: DNS.response(to: query, answers: [DNS.a(host, 77)]), resolver: resolver)
    }

    func testExchangeCrossesTheCodePinnedXPCBoundaryIntoTheServiceCache() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, requestTimeout: 2)
        defer { sink.invalidate() }
        let accepted = await sink.record(observation(rig))
        XCTAssertTrue(accepted)
        let names = await rig.service.verifiedHostnames(
            forAddress: "192.0.2.77", processInstanceID: rig.identity.subject.instanceID, userID: rig.identity.subject.effectiveUserID)
        XCTAssertEqual(names, ["sink.example"])
    }

    func testHostnameResolverIsSentWithoutAFabricatedAddress() throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let dot = try ResolverEndpoint(kind: .tls, host: "dot.example", serverName: "dot.example")
        let envelope = try XCTUnwrap(XPCDNSObservationSink.envelope(observation(rig, resolver: dot)))
        XCTAssertNil(envelope.resolverAddress)
        XCTAssertEqual(envelope.resolverHost, "dot.example")
        XCTAssertEqual(envelope.resolverTransport, .tls)
        XCTAssertEqual(envelope.resolverPort, 853)
        let numeric = try XCTUnwrap(XPCDNSObservationSink.envelope(observation(rig)))
        XCTAssertEqual(numeric.resolverAddress, "192.0.2.53")
        var short = observation(rig)
        short = DNSExchangeObservation(appAuditToken: Data([1, 2]), query: short.query, response: short.response, resolver: short.resolver)
        XCTAssertNil(XPCDNSObservationSink.envelope(short))
    }

    func testWrongServicePinIsRejectedAndNothingIsRecorded() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: wrong, requestTimeout: 1)
        defer { sink.invalidate() }
        let accepted = await sink.record(observation(rig))
        XCTAssertFalse(accepted)
        let names = await rig.service.verifiedHostnames(
            forAddress: "192.0.2.77", processInstanceID: rig.identity.subject.instanceID, userID: rig.identity.subject.effectiveUserID)
        XCTAssertNil(names)
    }

    func testUnavailableServiceFailsFastThenBacksOffWithoutReplayingOldObservations() async throws {
        let rig = try rig()
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        let sink = XPCDNSObservationSink(endpoint: endpoint, daemonPin: rig.pin, requestTimeout: 0.3, retryInterval: 30)
        defer { sink.invalidate() }
        let started = Date()
        let first = await sink.record(observation(rig))
        XCTAssertFalse(first)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let second = await sink.record(observation(rig))
        XCTAssertFalse(second, "retry backoff must keep a dead service from stalling every lookup")
    }

    func testServiceRejectsForgedResponsesSoSinkReportsFailure() async throws {
        let rig = try rig()
        defer { rig.listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, requestTimeout: 2)
        defer { sink.invalidate() }
        var forged = observation(rig)
        var response = forged.response
        response[0] ^= 0xFF
        forged = DNSExchangeObservation(appAuditToken: forged.appAuditToken, query: forged.query, response: response, resolver: forged.resolver)
        let accepted = await sink.record(forged)
        XCTAssertFalse(accepted)
    }
}
