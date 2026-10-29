import XCTest
import Foundation
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform
import PolicyWire

/// `ProviderRPC.activeDNSProfile` through the real code-pinned XPC boundary into the DNS proxy's profile source and watcher.
final class DNSProfileSourceTests: XCTestCase {
    private final class FakeProfiles: ActiveProfileProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var state = ActiveProfileState(profileID: nil, source: .startup)
        func set(_ id: String?) {
            lock.lock()
            state = ActiveProfileState(profileID: id, source: .manual, changedAt: testObservedAt)
            lock.unlock()
        }
        func activeProfileState() async -> ActiveProfileState { lock.withLock { state } }
    }
    private struct Rig {
        let pin: PeerCodePin
        let profiles: FakeProfiles
        let listener: AuthenticatedProviderListener
    }
    private func rig(withProvider: Bool = true) async throws -> Rig {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let profiles = FakeProfiles()
        if withProvider { await coordinator.setActiveProfileProvider(profiles) }
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: coordinator, dns: DNSAttributionService(cache: try DNSHostnameCache(), networkID: "test"))
        listener.activate()
        return Rig(pin: pin, profiles: profiles, listener: listener)
    }

    func testSourceFollowsTheServiceAcrossSwitchesWithoutARestart() async throws {
        let rig = try await rig()
        defer { rig.listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, requestTimeout: 2)
        defer { source.invalidate() }
        let none = try await source.currentActiveProfile()
        XCTAssertNil(none)
        rig.profiles.set("work")
        let work = try await source.currentActiveProfile()
        XCTAssertEqual(work, "work")
        rig.profiles.set(nil)
        let cleared = try await source.currentActiveProfile()
        XCTAssertNil(cleared)
    }

    /// macOS does not pass the saved providerConfiguration to the proxy; it fetches the settings the app stored with the service.
    func testProxyFetchesTheSettingsTheAppStoredWithTheService() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(try AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let stored = DNSProxySettings(source: .system)
        let json = try JSONSerialization.data(withJSONObject: stored.dictionary(), options: [.sortedKeys])
        let slot = SettingsSlot()
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])),
            dns: nil, proxySettings: { slot.value })
        listener.activate()
        defer { listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: listener.listener.endpoint, daemonPin: pin, requestTimeout: 2)
        defer { source.invalidate() }
        do {
            _ = try await source.storedProxySettings()
            XCTFail("nothing stored yet must not look like settings")
        } catch {}
        slot.value = json
        let fetched = try await source.storedProxySettings()
        XCTAssertEqual(try DNSProxySettings(options: [DNSProxySettings.optionsKey: fetched]), stored)
    }
    /// A system-only proxy without known system resolvers hands flows back to the OS (seen in the test VM at start).
    func testSystemOnlyRouterWithoutResolversCannotAnswerUntilTheyAreKnown() throws {
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: nil, systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        XCTAssertTrue(router.cannotAnswerAnything)
        router.setSystemResolvers((primary: try ResolverEndpoint(kind: .udp, host: "10.211.55.1"), secondary: nil))
        XCTAssertFalse(router.cannotAnswerAnything)
        XCTAssertNoThrow(try ResolverEndpoint(kind: .udp, host: "fe80::21c:42ff:fe00:18%en0"), "a scoped link-local resolver, as Parallels hands out")
    }
    private final class SettingsSlot: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        var value: Data? {
            get { lock.withLock { data } }
            set { lock.withLock { data = newValue } }
        }
    }

    func testWatcherSwitchesTheRunningRouterWhenTheServiceProfileChanges() async throws {
        let rig = try await rig()
        defer { rig.listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, requestTimeout: 2)
        defer { source.invalidate() }
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: "home", systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let watcher = DNSActiveProfileWatcher(source: source, router: router)
        rig.profiles.set("home")
        let unchanged = await watcher.refresh()
        XCTAssertFalse(unchanged)
        rig.profiles.set("work")
        let changed = await watcher.refresh()
        XCTAssertTrue(changed)
        XCTAssertEqual(router.activeProfile, "work")
        rig.profiles.set(nil)
        let cleared = await watcher.refresh()
        XCTAssertTrue(cleared)
        XCTAssertNil(router.activeProfile)
    }

    func testAnUnavailableServiceKeepsTheLastProfileInsteadOfClearingIt() async throws {
        let rig = try await rig(withProvider: false)
        defer { rig.listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, requestTimeout: 2)
        defer { source.invalidate() }
        do {
            _ = try await source.currentActiveProfile()
            XCTFail("a service without a profile source must not answer 'no profile'")
        } catch { XCTAssertEqual(error as? DNSProxyError, .serviceUnavailable) }
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: "work", systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let changed = await DNSActiveProfileWatcher(source: source, router: router).refresh()
        XCTAssertFalse(changed)
        XCTAssertEqual(router.activeProfile, "work")
    }

    func testWrongServicePinNeverYieldsAProfile() async throws {
        let rig = try await rig()
        defer { rig.listener.invalidate() }
        rig.profiles.set("secret-profile")
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: wrong, requestTimeout: 1)
        defer { source.invalidate() }
        do {
            _ = try await source.currentActiveProfile()
            XCTFail("accepted an answer from an unpinned peer")
        } catch {}
    }

    func testDeadServiceFailsFastAndBacksOff() async throws {
        let rig = try await rig()
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        let source = XPCDNSObservationSink(endpoint: endpoint, daemonPin: rig.pin, requestTimeout: 0.3, retryInterval: 30)
        defer { source.invalidate() }
        let started = Date()
        do {
            _ = try await source.currentActiveProfile()
            XCTFail()
        } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        do {
            _ = try await source.currentActiveProfile()
            XCTFail()
        } catch { XCTAssertEqual(error as? DNSProxyError, .serviceUnavailable) }
    }
}
