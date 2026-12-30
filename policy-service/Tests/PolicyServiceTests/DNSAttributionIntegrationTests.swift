import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import SharedTestSupport
import Testing

@testable import PolicyService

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

/// DNS attribution on the live identity resolver (these tests observe their own process), and through the real provider listener.
@Suite(.tags(.integration))
struct DNSAttributionIntegrationTests {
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

    @Test("observation is attributed only to observing process instance and user")
    func observationIsAttributedOnlyToObservingProcessInstanceAndUser() async throws {
        let me = try identity()
        let dns = try service()
        let outcome = try await dns.record(envelope(me.token))
        guard case .positive(let chain, let addresses) = outcome else {
            Issue.record("expected positive outcome")
            return
        }
        #expect(chain == ["app.example"])
        #expect(addresses == ["192.0.2.9"])
        let names = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: me.instance, userID: me.user)
        #expect(names == ["app.example"])
        let otherInstance = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: "audit-token:other", userID: me.user)
        #expect(otherInstance == nil)
        let otherUser = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: me.instance, userID: me.user &+ 1)
        #expect(otherUser == nil)
        let otherAddress = await dns.verifiedHostnames(forAddress: "192.0.2.10", processInstanceID: me.instance, userID: me.user)
        #expect(otherAddress == nil)
    }

    @Test("the CNAME chain selection and the TTL expiry decide the names")
    func cnameChainSelectionAndTTLExpiry() async throws {
        let me = try identity()
        let chain = [DNSPacketFixture.cname("www.app.example", "edge.cdn.example", ttl: 30), DNSPacketFixture.a("edge.cdn.example", [198, 51, 100, 4], ttl: 10)]
        let clock = ManualClock()
        let queried = try service(.queriedName, clock: clock)
        let full = try service(.fullChain, clock: clock)
        for dns in [queried, full] { try await dns.record(envelope(me.token, host: "www.app.example", answers: chain)) }
        clock.advance(by: 1)
        let queriedNames = await queried.verifiedHostnames(forAddress: "198.51.100.4", processInstanceID: me.instance, userID: me.user)
        let fullNames = await full.verifiedHostnames(forAddress: "198.51.100.4", processInstanceID: me.instance, userID: me.user)
        #expect(queriedNames == ["www.app.example"])
        #expect(fullNames == ["edge.cdn.example", "www.app.example"])
        // The minimum TTL of the chain and address records (10 s) bounds the attribution, on the service's clock.
        clock.advance(by: 10)
        let expired = await queried.verifiedHostnames(forAddress: "198.51.100.4", processInstanceID: me.instance, userID: me.user)
        #expect(expired == nil)
    }

    @Test("rejects malformed and mismatched observations")
    func rejectsMalformedAndMismatchedObservations() async throws {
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
            await #expect(throws: (any Error).self, "malformed observation accepted") {
                _ = try await dns.record(bad)
            }
        }
        let none = await dns.verifiedHostnames(forAddress: "192.0.2.9", processInstanceID: me.instance, userID: me.user)
        #expect(none == nil)
    }

    @Test("hostname configured resolver uses unspecified address and does not invent one")
    func hostnameConfiguredResolverUsesUnspecifiedAddressAndDoesNotInventOne() async throws {
        let me = try identity()
        let dns = try service()
        let outcome = try await dns.record(envelope(me.token, transport: .https, address: nil))
        guard case .positive = outcome else {
            Issue.record("expected positive outcome")
            return
        }
        #expect(DNSAttributionService.unspecifiedResolverAddress == "0.0.0.0")
    }

    @Test("DNS recorded over the provider listener gives a later flow its verified name")
    func realProviderIPCRecordsDNSAndLaterFlowCarriesVerifiedName() async throws {
        let me = try identity()
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(me.token)
        let pin = try PeerCodePin.codeDirectoryHash(#require(resolved.codeDirectoryHash))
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
        #expect(accepted)
        let garbage = await call { $0.observeDNS(payload: Data("not json".utf8), withReply: $1) }
        #expect(!garbage)
        var forged = envelope(me.token, host: "ipc.example")
        forged.response[1] ^= 1
        let forgedAccepted = await call { proxy, reply in proxy.observeDNS(payload: (try? WireCoding.encoder.encode(forged)) ?? Data(), withReply: reply) }
        #expect(!forgedAccepted)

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
        #expect(try WireCoding.decoder.decode(ProviderEvaluation.self, from: reply).state == .pending)
        let principal = AgentPrincipal(userID: me.user, sessionID: "audit-session:\(resolved.subject.auditSessionID)")
        let prompts = await policy.outstandingPrompts(for: principal)
        #expect(prompts.first?.flow.verifiedHostnames == ["ipc.example"])
        #expect(prompts.first?.flow.assertedHostname == "claimed.example")
    }

    /// Found in the test VM: a program with one UDP socket for several servers reached a site that was blocked for it. macOS had answered
    /// its lookup from the shared cache and names no such connection. A program that connected by TCP a minute after its lookup reached the
    /// blocked site as well.
    @Test("a connection without a name is denied by the name another program looked up, and never allowed by it")
    func unnamedConnectionIsDeniedByTheNameAnotherProgramLookedUp() async throws {
        let me = try identity()
        let browser = AuditTokenFixtures.synthetic(pid: 4_321, pidVersion: 7)
        let signing = FakeCodeSigning()
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: browser)
        let clock = ManualClock()
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: ProcessIdentityResolver(inspector: signing, clock: clock), clock: clock)
        _ = try await dns.record(envelope(browser, host: "time.example"))
        func action(_ rule: Action, _ mode: OperationMode, _ transport: Transport, _ address: String = "192.0.2.9") async throws -> Action? {
            let rules = [Rule(id: "site", action: rule, destination: Destination(.host, "time.example"))]
            let policy = try PolicyCoordinator(policy: Policy(rules: rules, mode: mode), clock: clock)
            let session = ProviderFlowSession(admission: policy, flowResolver: .ownProcess, dns: dns)
            let flow = ProviderFlowEnvelope(
                id: UUID(), sourceAppAuditToken: me.token, direction: .outgoing, transport: transport, remoteAddress: address, remotePort: 123,
                observedAt: clock.now())
            return try await session.evaluate(flow).decision?.action
        }
        #expect(try await action(.deny, .silentAllow, .udp) == .deny)
        #expect(try await action(.deny, .silentAllow, .udp, "192.0.2.10") == .allow, "another address")
        #expect(try await action(.deny, .silentAllow, .tcp) == .deny)
        #expect(try await action(.allow, .silentDeny, .udp) == .deny, "it gives no access")
        #expect(try await action(.allow, .silentDeny, .tcp) == .deny, "it gives no access")
        _ = try await dns.record(envelope(browser, host: "other.example"))
        #expect(try await action(.deny, .silentAllow, .tcp) == .allow, "it may mean the other site at this address")
        #expect(try await action(.deny, .silentAllow, .udp) == .deny)
    }

    /// Found in the test VM: after `curl`, run by another program, was refused the first address of a site, its next try at the site's other
    /// address arrived without a name. The lookup was recorded for curl, and the connection was looked up for the program that ran it.
    @Test("a tool run by another program keeps the names it looked up itself")
    func aToolRunByAnotherProgramKeepsTheNamesItLookedUp() async throws {
        let clock = ManualClock()
        let signing = FakeCodeSigning()
        let terminal = try scriptedToken(pid: 5_000)
        let tool = try scriptedToken(pid: 5_001)
        signing.register(.developer(identifier: "org.example.terminal", team: "TEAM123456"), auditToken: terminal)
        signing.register(.apple(identifier: "com.apple.curl"), auditToken: tool)
        let identity = ProcessIdentityResolver(inspector: signing, clock: clock)
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: identity, clock: clock)
        let browser = try scriptedToken(pid: 5_002)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: browser)
        _ = try await dns.record(envelope(browser, host: "other.example"))
        _ = try await dns.record(envelope(tool, host: "site.example"))
        let rules = [Rule(id: "site", action: .deny, destination: Destination(.host, "site.example"))]
        let session = ProviderFlowSession(
            admission: try PolicyCoordinator(policy: Policy(rules: rules, mode: .silentAllow), clock: clock),
            flowResolver: TrustedFlowResolver(
                identity: identity, responsible: ResponsibleAttribution { $0 == tool ? try? identity.resolve(auditToken: terminal) : nil }), dns: dns)
        func action(_ token: Data) async throws -> Action? {
            try await session.evaluate(
                ProviderFlowEnvelope(
                    id: UUID(), sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                    observedAt: clock.now())
            ).decision?.action
        }
        #expect(try await action(tool) == .deny, "the tool looked up which of the two sites at this address it wants")
        #expect(try await action(terminal) == .allow, "the terminal itself looked nothing up, so it may mean the other site")
    }

    /// A program that had used an allowed site could reach every other site on the same server a minute after its lookup, unasked.
    @Test("a site a program used before opens its own address only, and a blocked one stays blocked at a shared address")
    func aNameUsedBeforeDoesNotOpenAnotherSiteAtItsAddress() async throws {
        let clock = ManualClock()
        let signing = FakeCodeSigning()
        let program = try scriptedToken(pid: 5_000)
        let browser = try scriptedToken(pid: 5_002)
        signing.register(.developer(identifier: "org.example.program", team: "TEAM123456"), auditToken: program)
        signing.register(.developer(identifier: "org.example.browser", team: "TEAM123456"), auditToken: browser)
        let identity = ProcessIdentityResolver(inspector: signing, clock: clock)
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: identity, clock: clock)
        let site = [DNSPacketFixture.a("site.example", [192, 0, 2, 9]), DNSPacketFixture.a("site.example", [192, 0, 2, 10])]
        _ = try await dns.record(envelope(browser, host: "site.example", answers: site))
        _ = try await dns.record(envelope(browser, host: "other.example"))
        let decisions = DecisionRecorder()
        func action(_ rule: Action, _ mode: OperationMode, _ address: String, name: String? = nil) async throws -> Action? {
            let rules = [Rule(id: "site", action: rule, destination: Destination(.host, "site.example"))]
            let session = ProviderFlowSession(
                admission: try PolicyCoordinator(policy: Policy(rules: rules, mode: mode), clock: clock, observer: decisions),
                flowResolver: TrustedFlowResolver(identity: identity, responsible: ResponsibleAttribution { _ in nil }), dns: dns)
            let flow = ProviderFlowEnvelope(
                id: UUID(), sourceAppAuditToken: program, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443,
                assertedHostname: name, observedAt: clock.now())
            return try await session.evaluate(flow).decision?.action
        }
        #expect(try await action(.allow, .silentDeny, "192.0.2.9", name: "site.example") == .allow)
        clock.advance(by: 3_600)
        #expect(try await action(.allow, .silentDeny, "192.0.2.10") == .allow, "no other site is known there")
        #expect(try await action(.allow, .silentDeny, "192.0.2.9") == .deny, "it may mean the other site")
        let unnamed = try #require(decisions.events.last)
        #expect(TrafficRecorder.openEvent(for: unnamed).host == "192.0.2.9", "no rule named a site")
        #expect(try await action(.deny, .silentAllow, "192.0.2.9") == .deny, "the blocked site is the one it used")
        let refused = TrafficRecorder.openEvent(for: try #require(decisions.events.last))
        #expect(refused.host == "site.example" && refused.remoteAddress == "192.0.2.9", "the history says which site was refused")
        #expect(refused.detail?.verifiedHostnames.isEmpty == true, "and does not claim that the connection had this name")
    }

    /// The DNS proxy answers the lookup of a site blocked for one program, because macOS would give a refusal to all programs. So the filter
    /// alone has to keep that program out, also when macOS no longer names its connection.
    @Test("a site blocked for one program stays blocked for it without a name, and open for another program")
    func aSiteBlockedForOneProgramStaysBlockedForItWithoutAName() async throws {
        let clock = ManualClock()
        let signing = FakeCodeSigning()
        let blocked = try scriptedToken(pid: 5_000)
        let other = try scriptedToken(pid: 5_002)
        signing.register(.developer(identifier: "org.example.blocked", team: "TEAM123456"), auditToken: blocked)
        signing.register(.developer(identifier: "org.example.other", team: "TEAM123456"), auditToken: other)
        let identity = ProcessIdentityResolver(inspector: signing, clock: clock)
        let dns = DNSAttributionService(cache: try DNSHostnameCache(), identity: identity, clock: clock)
        var rule = Rule(id: "site", action: .deny, destination: Destination(.host, "site.example"))
        rule.process = IdentityPattern(codeIdentifier: "org.example.blocked")
        let session = ProviderFlowSession(
            admission: try PolicyCoordinator(policy: Policy(rules: [rule], mode: .silentAllow), clock: clock),
            flowResolver: TrustedFlowResolver(identity: identity, responsible: ResponsibleAttribution { _ in nil }), dns: dns)
        func action(_ token: Data, name: String? = nil) async throws -> Action? {
            try await session.evaluate(
                ProviderFlowEnvelope(
                    id: UUID(), sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                    assertedHostname: name, observedAt: clock.now())
            ).decision?.action
        }
        for token in [blocked, other] { _ = try await dns.record(envelope(token, host: "site.example")) }
        #expect(try await action(blocked) == .deny, "it looked the site up itself")
        #expect(try await action(blocked, name: "site.example") == .deny)
        #expect(try await action(other, name: "site.example") == .allow)
        #expect(try await action(other) == .allow)
        clock.advance(by: 3_600)
        #expect(try await action(blocked) == .deny, "long after the lookup expired")
        #expect(try await action(other) == .allow)
    }
}
