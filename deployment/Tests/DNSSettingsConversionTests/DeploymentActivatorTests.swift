import DNSProxyCore
import Foundation
import OpenConnectionKit
import PortsTestSupport
import Testing

@testable import DNSSettingsConversion

/// `DeploymentActivator` on in-memory ports: changed DNS settings are stored where the running proxy fetches them, and never turn one on.
@MainActor
struct DeploymentActivatorTests {
    /// The service settings the proxy reads, and the DNS settings of the app.
    private final class Settings {
        var dns = DNSSettings()
        var stored: String?
        var profile: String?
        /// Runs while the service stores the settings.
        var whileStoring: (() async -> Void)?
    }

    private let log = DeploymentCallLog()
    private let settings = Settings()
    private let dnsProxy: FakeDNSProxyConfigurationStore
    private let controller: DeploymentController
    private let activator: DeploymentActivator

    init() {
        let clock = ManualClock()
        dnsProxy = FakeDNSProxyConfigurationStore(name: "dnsProxy", log: log)
        controller = DeploymentController(
            clock: clock, systemExtensions: FakeSystemExtensionService(log: log), filterConfiguration: FakeFilterConfigurationStore(name: "filter", log: log),
            dnsProxyConfiguration: dnsProxy, daemon: FakeDaemonRegistration(log: log), loginItem: FakeLoginItem(), signingMetadata: FakeSigningMetadata())
        activator = DeploymentActivator(
            controller: controller, dnsSettings: { [settings] in settings.dns }, activeProfile: { [settings] in settings.profile },
            publishProxySettings: { [settings, log] json in
                guard settings.stored != json else { return }
                await settings.whileStoring?()
                settings.stored = json
                log.record("store settings")
            }, publishedProxySettings: { [settings] in settings.stored }, clock: clock)
    }

    /// A proxy that is on from before this launch: the controller knows its configuration and nothing of its settings.
    private func proxyFromAnEarlierLaunch() async throws {
        settings.stored = DeploymentActivator.json(try DNSProxySettings(appSettings: settings.dns))
        dnsProxy.isConfigured = true
        dnsProxy.isEnabled = true
        await controller.refreshInstalledState()
        #expect(controller.dnsProxyConfigurationStep == .completed)
        #expect(controller.dnsProxySettings == nil)
    }

    @Test("switching encryption on is stored for a proxy that was on before this launch, without touching its configuration")
    func switchingEncryptionOnReachesTheRunningProxy() async throws {
        try await proxyFromAnEarlierLaunch()
        #expect(activator.dnsSettingsAreApplied)
        settings.dns.enabled = true
        #expect(!activator.dnsSettingsAreApplied)
        await activator.applyDNSSettings()
        #expect(activator.dnsSettingsAreApplied)
        let expected = try DNSProxySettings(appSettings: settings.dns)
        #expect(settings.stored == DeploymentActivator.json(expected))
        #expect(dnsProxy.saved.isEmpty, "macOS does not start the running proxy again for it")
        #expect(controller.dnsProxyConfigurationStep == .completed, "the proxy never counts as off meanwhile")
    }

    @Test("switching encryption off again reaches it too")
    func switchingEncryptionOffReachesTheRunningProxy() async throws {
        settings.dns.enabled = true
        try await proxyFromAnEarlierLaunch()
        settings.dns.enabled = false
        await activator.applyDNSSettings()
        #expect(settings.stored == DeploymentActivator.json(DNSProxySettings(source: .system)))
    }

    @Test("a proxy without stored settings gets them")
    func aProxyWithoutStoredSettingsGetsThem() async throws {
        try await proxyFromAnEarlierLaunch()
        settings.stored = nil
        #expect(!activator.dnsSettingsAreApplied)
        await activator.applyDNSSettings()
        #expect(activator.dnsSettingsAreApplied)
    }

    @Test("unchanged settings, and a profile switch alone, are not stored again")
    func unchangedSettingsAreNotStoredAgain() async throws {
        try await proxyFromAnEarlierLaunch()
        await activator.applyDNSSettings()
        settings.profile = "work"
        await activator.applyDNSSettings()
        #expect(log.index(of: "store settings") == nil)
    }

    @Test("a proxy that is off stays off")
    func aProxyThatIsOffStaysOff() async {
        settings.dns.enabled = true
        await activator.applyDNSSettings()
        #expect(!activator.dnsSettingsAreApplied)
        #expect(settings.stored == nil)
        #expect(log.entries.isEmpty)
    }

    @Test("settings that are not valid leave the proxy with the ones it has and do not count as applied")
    func invalidSettingsLeaveTheProxyAlone() async throws {
        settings.dns.enabled = true
        try await proxyFromAnEarlierLaunch()
        let before = settings.stored
        settings.dns.primary = DNSResolverChoice(preset: nil, dnsProtocol: .https)
        await activator.applyDNSSettings()
        #expect(settings.stored == before)
        #expect(dnsProxy.saved.isEmpty)
        #expect(!activator.dnsSettingsAreApplied)
    }

    @Test("a proxy turned off while its settings were being stored is not turned on again")
    func aProxyTurnedOffMeanwhileStaysOff() async throws {
        try await proxyFromAnEarlierLaunch()
        settings.dns.enabled = true
        settings.whileStoring = { [settings, activator] in
            settings.whileStoring = nil
            _ = await activator.deactivate(.dnsProxy)
        }
        await activator.applyDNSSettings()
        for _ in 0..<200 { await Task.yield() }
        #expect(dnsProxy.saved.isEmpty)
        #expect(!dnsProxy.isEnabled)
        #expect(controller.dnsProxyConfigurationStep == .idle)
    }
}
