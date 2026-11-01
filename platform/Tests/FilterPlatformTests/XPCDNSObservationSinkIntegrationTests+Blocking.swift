import Clocks
import DNSResolver
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// The block check through the sink: the gate asks the service's real provider listener over the code-pinned channel, and an unreachable
/// service fails open (N01, N07).
extension XPCDNSObservationSinkIntegrationTests {
    @Test("the gate asks the real service over the code-pinned channel")
    func gateAsksTheRealServiceOverTheCodePinnedChannel() async throws {
        let myToken = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(myToken)
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        var group = RuleGroup(id: "ads", isBlocklist: true)
        group.name = "Ads"
        var rule = Rule(id: "r-ads", action: .deny, destination: Destination(.domain, "ads.example"))
        rule.groupID = "ads"
        var allow = Rule(id: "r-ok", action: .allow, destination: Destination(.host, "ok.ads.example"))
        allow.process = IdentityPattern(path: "/nonexistent")
        var scoped = Rule(id: "r-scoped", action: .deny, destination: Destination(.host, "me.example"))
        // the filter's own attribution (may be the responsible app)
        let resolver = TrustedDNSQueryIdentityResolver(resolver: .live, clock: SystemClock())
        scoped.process = IdentityPattern(path: try #require(resolver.identity(forAuditToken: myToken)).process.path)
        var elsewhere = Rule(id: "r-elsewhere", action: .deny, destination: Destination(.host, "else.example"))
        elsewhere.process = IdentityPattern(path: "/usr/bin/curl")
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [rule, allow, scoped, elsewhere], groups: [group]))
        let enabled = LockedFlag(true)
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: coordinator, dns: nil, dnsBlockingEnabled: { enabled.value })
        listener.activate()
        defer { listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: listener.listener.endpoint, daemonPin: pin, requestTimeout: 2)
        defer { sink.invalidate() }

        let results = await sink.check([
            DNSBlockQuery(name: "x.ads.example", queryType: 1, appAuditToken: myToken),
            DNSBlockQuery(name: "ok.ads.example", queryType: 1, appAuditToken: myToken),
            DNSBlockQuery(name: "me.example", queryType: 28, appAuditToken: myToken), DNSBlockQuery(name: "else.example", queryType: 1, appAuditToken: myToken),
            DNSBlockQuery(name: "fine.example", queryType: 1, appAuditToken: myToken)
        ])
        // ok.ads.example has an allow rule (for another process, which still counts): the filter decides per connection. else.example is
        // denied for curl only, and this process is not curl.
        #expect(
            results == [
                .blocked(DNSBlockVerdict(ruleID: "r-ads", groupID: "ads")), .allowed,
                .blocked(DNSBlockVerdict(ruleID: "r-scoped", groupID: nil)), .allowed, .allowed
            ])
        // Setting off: the service answers "not blocked" for everything.
        enabled.value = false
        let off = await sink.check([DNSBlockQuery(name: "x.ads.example", queryType: 1, appAuditToken: myToken)])
        #expect(off == [.allowed])
        // Too many or no queries never reach the wire.
        let none = await sink.check([])
        #expect(none.isEmpty)
        // End to end through the gate and handler.
        enabled.value = true
        let handler = DNSQueryHandler(upstream: ScriptedUpstream.answering(), blocker: DNSBlockGate(checker: sink, timeout: 2))
        let reply = try #require(await handler.handle(DNS.query("x.ads.example"), channel: .datagram, appAuditToken: myToken))
        #expect(try DNSWireParser.parse(reply).answers.first?.ttl == 60)
        #expect(handler.statistics.snapshot.blocked == 1)
    }

    @Test("an unreachable service fails open through the real sink")
    func unreachableServiceFailsOpenThroughTheRealSink() async throws {
        let myToken = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(try AuditProcessIdentity.resolveTrustedAuditToken(myToken).codeDirectoryHash))
        let listener = NSXPCListener.anonymous()  // nobody listens: the connection never becomes ready
        let sink = XPCDNSObservationSink(endpoint: listener.endpoint, daemonPin: pin, requestTimeout: 0.1)
        defer { sink.invalidate() }
        let results = await sink.check([DNSBlockQuery(name: "x.example", queryType: 1, appAuditToken: myToken)])
        #expect(results == [.unavailable])
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool
    init(_ value: Bool) { flag = value }
    var value: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}
