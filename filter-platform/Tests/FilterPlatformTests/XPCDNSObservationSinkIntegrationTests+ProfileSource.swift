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

/// `ProviderRPC.activeDNSProfile` and `dnsProxySettings` through the real code-pinned XPC boundary into the DNS proxy's profile source
/// and watcher.
extension XPCDNSObservationSinkIntegrationTests {
    private final class FakeProfiles: ActiveProfileProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var state = ActiveProfileState(profileID: nil, source: .startup)
        private var revision: UInt64?
        func settingsChanged(to revision: UInt64) { lock.withLock { self.revision = revision } }
        func settingsRevision() async -> UInt64? { lock.withLock { revision } }
        func set(_ id: String?) {
            lock.lock()
            state = ActiveProfileState(profileID: id, source: .manual, changedAt: testObservedAt)
            lock.unlock()
        }
        func activeProfileState() async -> ActiveProfileState { lock.withLock { state } }
    }
    private final class SettingsSlot: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        var value: Data? {
            get { lock.withLock { data } }
            set { lock.withLock { data = newValue } }
        }
    }
    private struct ProfileRig {
        let pin: PeerCodePin
        let profiles: FakeProfiles
        let listener: AuthenticatedProviderListener
    }
    private func profileRig(withProvider: Bool = true) async throws -> ProfileRig {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(try #require(identity.codeDirectoryHash))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let profiles = FakeProfiles()
        if withProvider { await coordinator.setActiveProfileProvider(profiles) }
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: coordinator, dns: DNSAttributionService(cache: try DNSHostnameCache(), networkID: "test"))
        listener.activate()
        return ProfileRig(pin: pin, profiles: profiles, listener: listener)
    }

    @Test("the source follows the service across profile switches without a restart")
    func sourceFollowsTheServiceAcrossSwitchesWithoutARestart() async throws {
        let rig = try await profileRig()
        defer { rig.listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: ManualClock())
        defer { source.invalidate() }
        let none = try await source.currentState().activeProfile
        #expect(none == nil)
        rig.profiles.set("work")
        let work = try await source.currentState().activeProfile
        #expect(work == "work")
        rig.profiles.set(nil)
        let cleared = try await source.currentState().activeProfile
        #expect(cleared == nil)
    }

    @Test("the service says when its settings changed, and an older one says nothing")
    func theServiceSaysWhenItsSettingsChanged() async throws {
        let rig = try await profileRig()
        defer { rig.listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: ManualClock())
        defer { source.invalidate() }
        #expect(try await source.currentState().settingsRevision == nil)
        rig.profiles.settingsChanged(to: 7)
        #expect(try await source.currentState().settingsRevision == 7)
    }

    /// macOS does not pass the saved providerConfiguration to the proxy; it fetches the settings the app stored with the service.
    @Test("the proxy fetches the settings the app stored with the service")
    func proxyFetchesTheSettingsTheAppStoredWithTheService() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(try #require(try AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let stored = DNSProxySettings(source: .system)
        let json = try JSONSerialization.data(withJSONObject: stored.dictionary(), options: [.sortedKeys])
        let slot = SettingsSlot()
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])),
            dns: nil, proxySettings: { slot.value })
        listener.activate()
        defer { listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: listener.listener.endpoint, daemonPin: pin, clock: ManualClock())
        defer { source.invalidate() }
        await #expect(throws: (any Error).self, "nothing stored yet must not look like settings") { _ = try await source.storedProxySettings() }
        slot.value = json
        let fetched = try await source.storedProxySettings()
        #expect(try DNSProxySettings(options: [DNSProxySettings.optionsKey: fetched]) == stored)
    }

    @Test("the watcher switches the running router when the service's profile changes")
    func watcherSwitchesTheRunningRouterWhenTheServiceProfileChanges() async throws {
        let rig = try await profileRig()
        defer { rig.listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: ManualClock())
        defer { source.invalidate() }
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: "home", systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let watcher = DNSActiveProfileWatcher(source: source, router: router)
        rig.profiles.set("home")
        let unchanged = await watcher.refresh()
        #expect(!unchanged)
        rig.profiles.set("work")
        let changed = await watcher.refresh()
        #expect(changed)
        #expect(router.activeProfile == "work")
        rig.profiles.set(nil)
        let cleared = await watcher.refresh()
        #expect(cleared)
        #expect(router.activeProfile == nil)
    }

    @Test("an unavailable service keeps the last profile instead of clearing it")
    func unavailableServiceKeepsTheLastProfileInsteadOfClearingIt() async throws {
        let rig = try await profileRig(withProvider: false)
        defer { rig.listener.invalidate() }
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: rig.pin, clock: ManualClock())
        defer { source.invalidate() }
        await #expect(throws: DNSProxyError.serviceUnavailable, "a service without a profile source must not answer 'no profile'") {
            _ = try await source.currentState()
        }
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: "work", systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let changed = await DNSActiveProfileWatcher(source: source, router: router).refresh()
        #expect(!changed)
        #expect(router.activeProfile == "work")
    }

    @Test("a wrong service pin never yields a profile")
    func wrongServicePinNeverYieldsAProfile() async throws {
        let rig = try await profileRig()
        defer { rig.listener.invalidate() }
        rig.profiles.set("secret-profile")
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x42, count: 20))
        let source = XPCDNSObservationSink(endpoint: rig.listener.listener.endpoint, daemonPin: wrong, requestTimeout: 1)
        defer { source.invalidate() }
        await #expect(throws: (any Error).self, "accepted an answer from an unpinned peer") { _ = try await source.currentState() }
    }

    @Test("a dead service fails fast and backs off")
    func deadServiceFailsFastAndBacksOff() async throws {
        let rig = try await profileRig()
        let endpoint = rig.listener.listener.endpoint
        rig.listener.invalidate()
        let source = XPCDNSObservationSink(endpoint: endpoint, daemonPin: rig.pin, requestTimeout: 0.3)
        defer { source.invalidate() }
        let started = Date()
        await #expect(throws: (any Error).self, "a dead service must fail the call") { _ = try await source.currentState() }
        #expect(Date().timeIntervalSince(started) < 3)
        await #expect(throws: DNSProxyError.serviceUnavailable) { _ = try await source.currentState() }
    }
}
