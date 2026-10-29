import XCTest
import Clocks
import Foundation
import PolicyCore
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import ConnectionHistory
@testable import PolicyService
import PolicyWire

final class DNSAttributionTests: XCTestCase, @unchecked Sendable {
    /// The live identity resolver (these tests observe their own process) on `clock`.
    private func service(_ selection: DNSNameSelection = .queriedName, clock: any WallClock = SystemClock()) throws -> DNSAttributionService {
        DNSAttributionService(
            cache: try DNSHostnameCache(), networkID: "test-net", selection: selection, identity: ProcessIdentityResolver.live, clock: clock)
    }
    private func identity() throws -> (token: Data, instance: String, user: UInt32) {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        return (token, resolved.subject.instanceID, resolved.subject.effectiveUserID)
    }
    private func envelope(
        _ token: Data, host: String = "app.example", answers: [DNSPacketFixture.Record]? = nil, transport: DNSResolverTransport = .udp,
        address: String? = "192.0.2.53"
    ) -> DNSObservationEnvelope {
        let query = DNSPacketFixture.query(host)
        let records = answers ?? [DNSPacketFixture.a(host, [192, 0, 2, 9])]
        return DNSObservationEnvelope(
            appAuditToken: token, query: query, response: DNSPacketFixture.response(to: query, answers: records), resolverHost: address ?? "dns.example",
            resolverAddress: address, resolverPort: 53, resolverTransport: transport)
    }

    func testObservationIsAttributedOnlyToObservingProcessInstanceAndUser() async throws {
        let me = try identity()
        let dns = try service()
        let outcome = try await dns.record(envelope(me.token))
        guard case .positive(let count) = outcome else { return XCTFail("expected positive outcome") }
        XCTAssertEqual(count, 1)
        let names = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: me.instance, userID: me.user)
        XCTAssertEqual(names, ["app.example"])
        let otherInstance = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: "audit-token:other", userID: me.user)
        XCTAssertNil(otherInstance)
        let otherUser = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: me.instance, userID: me.user &+ 1)
        XCTAssertNil(otherUser)
        let otherAddress = await dns.verifiedHostnames(forAddress: "192.0.2.10", processInstanceID: me.instance, userID: me.user)
        XCTAssertNil(otherAddress)
    }

    func testCNAMEChainSelectionAndTTLExpiry() async throws {
        let me = try identity()
        let chain = [DNSPacketFixture.cname("www.app.example", "edge.cdn.example", ttl: 30), DNSPacketFixture.a("edge.cdn.example", [198, 51, 100, 4], ttl: 10)]
        let clock = ManualClock()
        let queried = try service(.queriedName, clock: clock)
        let full = try service(.fullChain, clock: clock)
        for dns in [queried, full] { try await dns.record(envelope(me.token, host: "www.app.example", answers: chain)) }
        clock.advance(by: 1)
        let queriedNames = await queried.verifiedHostnames(forAddress: "198.51.100.4", processInstanceID: me.instance, userID: me.user)
        let fullNames = await full.verifiedHostnames(forAddress: "198.51.100.4", processInstanceID: me.instance, userID: me.user)
        XCTAssertEqual(queriedNames, ["www.app.example"])
        XCTAssertEqual(fullNames, ["edge.cdn.example", "www.app.example"])
        // The minimum TTL of the chain and address records (10 s) bounds the attribution, on the service's clock.
        clock.advance(by: 10)
        let expired = await queried.verifiedHostnames(forAddress: "198.51.100.4", processInstanceID: me.instance, userID: me.user)
        XCTAssertNil(expired)
    }

    /// The observing process is resolved through the injected identity port: one it cannot find is refused, and one it scripts is
    /// the scope of the names, without the real Security API.
    func testObservationsAreScopedByTheInjectedResolver() async throws {
        let signing = FakeCodeSigning()
        let scripted = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: scripted)
        let dns = DNSAttributionService(
            cache: try DNSHostnameCache(), networkID: "test-net", identity: ProcessIdentityResolver(inspector: signing, clock: ManualClock()),
            clock: ManualClock())
        let unknown = AuditTokenFixtures.synthetic(pid: 4_322)
        do {
            _ = try await dns.record(envelope(unknown))
            XCTFail("an observation from a process the port cannot find was recorded")
        } catch { XCTAssertEqual(error as? IdentityResolutionError, .guestLookupFailed(FakeCodeSigning.noSuchCode)) }
        _ = try await dns.record(envelope(scripted))
        let instance = "audit-token:" + scripted.base64EncodedString()
        let names = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: instance, userID: 0)
        XCTAssertEqual(names, ["app.example"])
    }

    func testRejectsMalformedAndMismatchedObservations() async throws {
        let me = try identity()
        let dns = try service()
        var wrongID = envelope(me.token)
        wrongID.response[0] ^= 0xff
        var badTransport = envelope(me.token)
        badTransport.resolverTransport = .unknown("carrier-pigeon")
        var shortQuery = envelope(me.token)
        shortQuery.query = Data([1, 2, 3])
        var badToken = envelope(me.token)
        badToken.appAuditToken = Data(repeating: 1, count: 3)
        var truncated = envelope(me.token)
        truncated.response = truncated.response.prefix(20)
        for bad in [wrongID, badTransport, shortQuery, badToken, truncated] {
            do {
                _ = try await dns.record(bad)
                XCTFail("malformed observation accepted")
            } catch {}
        }
        let none = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: me.instance, userID: me.user)
        XCTAssertNil(none)
    }

    func testHostnameConfiguredResolverUsesUnspecifiedAddressAndDoesNotInventOne() async throws {
        let me = try identity()
        let dns = try service()
        let outcome = try await dns.record(envelope(me.token, transport: .https, address: nil))
        guard case .positive = outcome else { return XCTFail("expected positive outcome") }
        XCTAssertEqual(DNSAttributionService.unspecifiedResolverAddress, "0.0.0.0")
    }

    func testRealProviderIPCRecordsDNSAndLaterFlowCarriesVerifiedName() async throws {
        let me = try identity()
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(me.token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(resolved.codeDirectoryHash))
        let policy = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: policy, flowResolver: .ownProcess, dns: try service())
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: ProviderRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        func call(_ send: (any ProviderRPC, @escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
            await withCheckedContinuation { continuation in
                let gate = BoolGate(continuation)
                guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in gate.finish(false) }) as? ProviderRPC else {
                    gate.finish(false)
                    return
                }
                send(proxy) { gate.finish($0) }
            }
        }
        let good = try WireCoding.encoder.encode(envelope(me.token, host: "ipc.example"))
        let accepted = await call { $0.observeDNS(payload: good, withReply: $1) }
        XCTAssertTrue(accepted)
        let garbage = await call { $0.observeDNS(payload: Data("not json".utf8), withReply: $1) }
        XCTAssertFalse(garbage)
        var forged = envelope(me.token, host: "ipc.example")
        forged.response[1] ^= 1
        let forgedAccepted = await call { proxy, reply in proxy.observeDNS(payload: (try? WireCoding.encoder.encode(forged)) ?? Data(), withReply: reply) }
        XCTAssertFalse(forgedAccepted)

        let flow = ProviderFlowEnvelope(
            id: UUID(), sourceAppAuditToken: me.token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
            assertedHostname: "claimed.example", observedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let payload = try WireCoding.encoder.encode(flow)
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? ProviderRPC else {
                return continuation.resume(throwing: DNSAttributionError.invalidEnvelope)
            }
            proxy.evaluate(payload: payload) { data, error in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: DNSAttributionError.invalidEnvelope) }
            }
        }
        XCTAssertEqual(try WireCoding.decoder.decode(ProviderEvaluation.self, from: reply).state, .pending)
        let principal = AgentPrincipal(userID: me.user, sessionID: "audit-session:\(resolved.subject.auditSessionID)")
        let prompts = await policy.outstandingPrompts(for: principal)
        XCTAssertEqual(prompts.first?.flow.verifiedHostnames, ["ipc.example"])
        XCTAssertEqual(prompts.first?.flow.assertedHostname, "claimed.example")
    }
}
private final class BoolGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func finish(_ value: Bool) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}
