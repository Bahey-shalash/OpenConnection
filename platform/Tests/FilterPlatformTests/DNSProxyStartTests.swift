import XCTest
import Foundation
import NetworkExtension
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform

/// What `startProxy` builds from the settings it is given (SRP-PLAT-04), read from the running engine. The test process has no
/// signed bundle metadata, so the service channel cannot be made: only the starts that need no channel can run. Written against the
/// provider before the composition left it, so the move keeps them.
@available(macOS 15.4, *)
final class DNSProxyStartTests: XCTestCase {
    private func provider() -> XPCDNSProxyProvider {
        EntitlementBypass.install()
        return XPCDNSProxyProvider()
    }
    private func settings(recordAttribution: Bool) throws -> DNSProxySettings {
        var settings = DNSProxySettings(source: .explicit(primary: try ResolverEndpoint(kind: .udp, host: "192.0.2.53"), secondary: nil))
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
    func testAStartWithoutAttributionAndWithoutAChannelRunsTheProxyAlone() async throws {
        let provider = provider()
        let error = await start(provider, try settings(recordAttribution: false).dictionary())
        XCTAssertNil(error)
        let engine = try XCTUnwrap(engine(provider))
        XCTAssertNil(engine.handler.sink)
        XCTAssertNil(engine.handler.telemetry)
        XCTAssertNil(engine.handler.blocker)
        XCTAssertEqual(engine.handler.maximumUDPPayload, 1400)
        XCTAssertEqual(engine.handler.sinkTimeout, 0.25)
        XCTAssertEqual(engine.limits, DNSProxyLimits(maximumFlows: 100, maximumQueriesInFlightPerFlow: 7, idleTimeout: 45))
        let router = try XCTUnwrap(engine.handler.upstream as? DNSRoutedUpstream)
        XCTAssertEqual(router.activeProfile, "work")
        XCTAssertEqual(router.decision(for: try XCTUnwrap(DNSDomain("www.corp.example"))).reason, .exception(domain: "corp.example", profile: "work"))
        XCTAssertEqual(router.decision(for: try XCTUnwrap(DNSDomain("other.example"))).reason, .base)
        await stop(provider)
        XCTAssertNil(self.engine(provider), "a stop drops the engine")
    }

    /// A second start while one runs is refused, and a start after a stop builds a new engine.
    func testASecondStartIsRefusedAndAStartAfterAStopRunsAgain() async throws {
        let provider = provider()
        let dictionary = try settings(recordAttribution: false).dictionary()
        let first = await start(provider, dictionary)
        XCTAssertNil(first)
        let running = try XCTUnwrap(engine(provider))
        let second = await start(provider, dictionary)
        XCTAssertEqual(second as? DNSProxyError, .alreadyStarted)
        XCTAssertTrue(engine(provider) === running, "the running engine stays")
        await stop(provider)
        let again = await start(provider, dictionary)
        XCTAssertNil(again)
        XCTAssertNotNil(engine(provider))
        XCTAssertFalse(engine(provider) === running)
        await stop(provider)
    }

    /// Attribution needs the service channel, so without the signed bundle metadata the start fails and builds nothing.
    func testAStartWithAttributionButNoBundleMetadataFails() async throws {
        let provider = provider()
        let error = await start(provider, try settings(recordAttribution: true).dictionary())
        XCTAssertEqual(error as? DNSProxyError, .invalidBundleConfiguration)
        XCTAssertNil(engine(provider))
    }

    /// Settings the strict decoder refuses fail the start with its error and build nothing.
    func testInvalidSettingsFailTheStart() async throws {
        let provider = provider()
        var dictionary = try settings(recordAttribution: false).dictionary()
        dictionary["schema"] = 99
        let error = await start(provider, dictionary)
        XCTAssertEqual(error as? DNSProxySettingsError, .invalid("unsupported schema"))
        XCTAssertNil(engine(provider))
    }
}
