import DNSResolver
import Foundation
import NetworkExtension
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Synchronization
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// What `XPCDNSProxyProvider.startProxy` builds from the settings it is given (SRP-PLAT-04), read from the running engine. The test
/// process has no signed bundle metadata, so the service channel cannot be made: only the starts that need no channel can run. Written
/// against the provider before the composition left it, so the move keeps them. A stop that arrives during a start is in
/// `DNSProxyProviderTests+StopDuringStart`.
struct DNSProxyProviderTests {
    private func provider() -> XPCDNSProxyProvider {
        EntitlementBypass.install()
        return XPCDNSProxyProvider()
    }
    private func settings(recordAttribution: Bool) throws -> DNSProxySettings {
        let resolver = try ResolverEndpoint(kind: .tls, host: "192.0.2.53", serverName: "dot.example")
        var settings = DNSProxySettings(source: .explicit(primary: resolver, secondary: nil))
        settings.recordAttribution = recordAttribution
        settings.maximumUDPPayload = 1400
        settings.maximumConcurrentFlows = 100
        settings.maximumQueriesInFlightPerFlow = 7
        settings.flowIdleTimeout = 45
        settings.exceptions = [try DNSExceptionRule(domain: "corp.example", server: "192.0.2.1", profile: "work")]
        settings.activeProfile = "work"
        return settings
    }
    private func start(_ provider: XPCDNSProxyProvider, _ settings: [String: Any]?) async -> Error? {
        await withCheckedContinuation { continuation in
            provider.startProxy(options: [DNSProxySettings.optionsKey: settings as Any]) { continuation.resume(returning: $0) }
        }
    }
    private func stop(_ provider: XPCDNSProxyProvider) async {
        await withCheckedContinuation { continuation in provider.stopProxy(with: .userInitiated) { continuation.resume() } }
    }
    private func engine(_ provider: XPCDNSProxyProvider) -> DNSProxyEngine? {
        guard let child = Mirror(reflecting: provider).children.first(where: { $0.label == "engine" }) else {
            preconditionFailure("XPCDNSProxyProvider no longer has an `engine`")
        }
        return child.value as? DNSProxyEngine
    }

    /// Without attribution and without a service channel the proxy runs on its own: the handler has no attribution sink, no
    /// telemetry and no blocking, and the limits, the UDP payload, the routes and the active profile come from the settings.
    @Test("a start without attribution and without a channel runs the proxy alone")
    func aStartWithoutAttributionAndWithoutAChannelRunsTheProxyAlone() async throws {
        let provider = provider()
        let error = await start(provider, try settings(recordAttribution: false).dictionary())
        #expect(error == nil)
        let engine = try #require(engine(provider))
        #expect(engine.handler.sink == nil)
        #expect(engine.handler.telemetry == nil)
        #expect(engine.handler.blocker == nil)
        #expect(engine.handler.maximumUDPPayload == 1400)
        #expect(engine.handler.sinkTimeout == 0.25)
        #expect(engine.limits == DNSProxyLimits(maximumFlows: 200, maximumFlowsPerProgram: 100, maximumQueriesInFlightPerFlow: 7, idleTimeout: 45))
        let router = try #require(engine.handler.upstream as? DNSRoutedUpstream)
        #expect(router.activeProfile == "work")
        #expect(router.decision(for: try #require(DNSDomain("www.corp.example"))).reason == .exception(domain: "corp.example", profile: "work"))
        #expect(router.decision(for: try #require(DNSDomain("other.example"))).reason == .base)
        await stop(provider)
        #expect(self.engine(provider) == nil, "a stop drops the engine")
    }

    /// A second start while one runs is refused, and a start after a stop builds a new engine.
    @Test("a second start is refused and a start after a stop runs again")
    func aSecondStartIsRefusedAndAStartAfterAStopRunsAgain() async throws {
        let provider = provider()
        let dictionary = try settings(recordAttribution: false).dictionary()
        let first = await start(provider, dictionary)
        #expect(first == nil)
        let running = try #require(engine(provider))
        let second = await start(provider, dictionary)
        #expect(second as? DNSProxyError == .alreadyStarted)
        #expect(engine(provider) === running, "the running engine stays")
        await stop(provider)
        let again = await start(provider, dictionary)
        #expect(again == nil)
        #expect(engine(provider) != nil)
        #expect(!(engine(provider) === running))
        await stop(provider)
    }

    @Test("a network change gives the running proxy the new system resolvers, and a stop ends the watch")
    func aNetworkChangeReachesTheRunningProxy() async throws {
        final class Watch {
            let changed: @Sendable (Bool) -> Void
            init(_ changed: @escaping @Sendable (Bool) -> Void) { self.changed = changed }
        }
        weak var watch: Watch?
        let resolver = try ResolverEndpoint(kind: .udp, host: "192.0.2.1")
        let provider = provider()
        provider.watchNetwork = { changed in
            let made = Watch(changed)
            watch = made
            return made
        }
        provider.systemResolvers = { (nil, scoped: []) }
        var settings = DNSProxySettings(source: .system)
        settings.recordAttribution = false
        #expect(await start(provider, settings.dictionary()) == nil)
        let router = try #require(engine(provider)?.handler.upstream as? DNSRoutedUpstream)
        #expect(router.cannotAnswerAnything, "no network yet")
        provider.systemResolvers = { ((resolver, nil), scoped: []) }
        try #require(watch).changed(true)
        #expect(!router.cannotAnswerAnything, "without a new flow")
        await stop(provider)
        #expect(watch == nil)
    }

    @Test("a burst of flows reads the system resolvers once, and every flow does when macOS tells of no changes", arguments: [true, false])
    func flowsShareOneReadingOfTheResolvers(isWatching: Bool) async throws {
        final class Watch {}
        let changed = Mutex<(@Sendable (Bool) -> Void)?>(nil)
        let known = Mutex<ResolverEndpoint?>(try ResolverEndpoint(kind: .udp, host: "192.0.2.1"))
        let clock = ManualClock()
        let reads = Mutex(0)
        let provider = provider()
        provider.clock = clock
        provider.watchNetwork = { change in
            changed.withLock { $0 = change }
            return isWatching ? Watch() : nil
        }
        provider.systemResolvers = {
            reads.withLock { $0 += 1 }
            return (known.withLock { $0 }.map { ($0, nil) }, scoped: [])
        }
        var settings = DNSProxySettings(source: .system)
        settings.recordAttribution = false
        #expect(await start(provider, settings.dictionary()) == nil)
        func readings(ofFlows count: Int) -> Int {
            reads.withLock { $0 = 0 }
            for _ in 0..<count { provider.followSystemResolversForNewFlow() }
            return reads.withLock { $0 }
        }
        #expect(readings(ofFlows: 20) == (isWatching ? 1 : 20), "the first flow of a new proxy reads them")
        #expect(readings(ofFlows: 20) == (isWatching ? 0 : 20))
        clock.advance(by: XPCDNSProxyProvider.resolversStayFresh)
        #expect(readings(ofFlows: 20) == (isWatching ? 1 : 20), "they are read again after a while")
        // macOS may still name the servers of the network before.
        changed.withLock { $0 }?(true)
        #expect(readings(ofFlows: 20) == 20, "every flow reads them right after a change")
        clock.advance(by: XPCDNSProxyProvider.resolversStayFresh)
        #expect(readings(ofFlows: 20) == (isWatching ? 1 : 20), "the change has settled")
        known.withLock { $0 = nil }
        clock.advance(by: XPCDNSProxyProvider.resolversStayFresh)
        #expect(readings(ofFlows: 20) == 20, "none known yet")
        await stop(provider)
    }

    @Test("a reading that the proxy before began does not keep a new proxy from reading the system resolvers")
    func aReadingOfTheProxyBeforeDoesNotCount() async throws {
        final class Watch {}
        let resolver = try ResolverEndpoint(kind: .udp, host: "192.0.2.1")
        let reads = Mutex(0)
        let holds = Mutex(false)
        let isHeld = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        let provider = provider()
        provider.clock = ManualClock()
        provider.savedSettings = InMemorySavedSettings()
        provider.watchNetwork = { _ in Watch() }
        provider.systemResolvers = {
            let isFirst = holds.withLock { hold in
                defer { hold = false }
                return hold
            }
            if isFirst {
                isHeld.withLock { $0 = true }
                release.wait()
            }
            reads.withLock { $0 += 1 }
            return ((resolver, nil), scoped: [])
        }
        var settings = DNSProxySettings(source: .system)
        settings.recordAttribution = false
        #expect(await start(provider, settings.dictionary()) == nil)

        holds.withLock { $0 = true }
        nonisolated(unsafe) let old = provider
        let flow = Task.detached { old.followSystemResolversForNewFlow() }
        await until("macOS is asked for a flow of the first proxy") { isHeld.withLock { $0 } }
        settings.maximumUDPPayload = 1400
        provider.makeSettingsSource = { [settings] in FixedSettingsSource(settings.dictionary()) }
        #expect(await provider.adoptStoredSettings())
        release.signal()
        await flow.value

        reads.withLock { $0 = 0 }
        provider.followSystemResolversForNewFlow()
        #expect(reads.withLock { $0 } == 1, "the first flow of the new proxy reads them")
        await stop(provider)
    }

    @Test("only a new network, not a new resolver, makes open connections suspect")
    func whatCountsAsANetworkChange() {
        #expect(NetworkChangeWatch.isNetworkChange(["State:/Network/Global/DNS", "State:/Network/Global/IPv4"]))
        #expect(!NetworkChangeWatch.isNetworkChange(["State:/Network/Global/DNS", "State:/Network/Service/AB/DNS"]))
        #expect(NetworkChangeWatch(onChange: { _ in }) != nil, "macOS accepts the watch")
    }

    /// Attribution needs the service channel, so without the signed bundle metadata the start fails and builds nothing.
    @Test("a start with attribution but no bundle metadata fails")
    func aStartWithAttributionButNoBundleMetadataFails() async throws {
        let provider = provider()
        let error = await start(provider, try settings(recordAttribution: true).dictionary())
        #expect(error as? DNSProxyError == .invalidBundleConfiguration)
        #expect(engine(provider) == nil)
    }

    /// Settings the strict decoder refuses fail the start with its error and build nothing.
    @Test("invalid settings fail the start")
    func invalidSettingsFailTheStart() async throws {
        let provider = provider()
        var dictionary = try settings(recordAttribution: false).dictionary()
        dictionary["schema"] = 99
        let error = await start(provider, dictionary)
        #expect(error as? DNSProxySettingsError == .invalid("unsupported schema"))
        #expect(engine(provider) == nil)
    }

    /// The text of a log message is public, its detail is not. The name of an exception can be one from inside a company network.
    @Test("a refused exception does not show its domain in the public log, neither at the start nor while the proxy runs")
    func aRefusedExceptionKeepsItsDomainOutOfThePublicLog() async throws {
        let lines = Mutex<[(message: String, detail: String?)]>([])
        let provider = provider()
        provider.log = ServiceLog(subsystem: "local.openconnection.test")
        provider.log.setSink { _, level, message, detail in
            if level == .error { lines.withLock { $0.append((message, detail)) } }
        }
        let good = try settings(recordAttribution: false).dictionary()
        var refused = good
        refused["exceptions"] = [["domain": "secret site.example"]]

        #expect(await start(provider, refused) != nil)
        #expect(await start(provider, good) == nil)
        provider.makeSettingsSource = { FixedSettingsSource(refused) }
        #expect(await provider.adoptStoredSettings())
        await stop(provider)

        let logged = lines.withLock { $0 }
        #expect(logged.count == 2)
        #expect(!logged.contains { $0.message.contains("secret") })
        #expect(logged.allSatisfy { $0.detail?.contains("secret site.example") == true }, "the reason is there for who may read it")
    }
}

private final class FixedSettingsSource: DNSStoredSettingsSource, @unchecked Sendable {
    private let settings: [String: Any]
    init(_ settings: [String: Any]) { self.settings = settings }
    func storedProxySettings() async throws -> [String: Any] { settings }
    func invalidate() {}
}
