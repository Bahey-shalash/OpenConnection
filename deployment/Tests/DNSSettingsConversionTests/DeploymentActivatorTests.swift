import DNSProxyCore
import Foundation
import OpenConnectionKit
import PolicyWire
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
        /// What the proxy says it runs with.
        var running: String?
        /// The proxy fetched what is stored and says so.
        func proxyTakesThem() throws { running = try DNSProxySettings(dictionary: storedDictionary()).fingerprint }
        private func storedDictionary() -> [String: Any]? { stored.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } }
        /// Runs while the service stores the settings.
        var whileStoring: (() async -> Void)?
    }

    private let log = DeploymentCallLog()
    private let settings = Settings()
    private let dnsProxy: FakeDNSProxyConfigurationStore
    private let controller: DeploymentController
    private let activator: DeploymentActivator
    private let clock = ManualClock()
    private let extensions: FakeSystemExtensionService

    init() {
        dnsProxy = FakeDNSProxyConfigurationStore(name: "dnsProxy", log: log)
        extensions = FakeSystemExtensionService(log: log)
        controller = DeploymentController(
            clock: clock, systemExtensions: extensions, filterConfiguration: FakeFilterConfigurationStore(name: "filter", log: log),
            dnsProxyConfiguration: dnsProxy, daemon: FakeDaemonRegistration(log: log), loginItem: FakeLoginItem(), signingMetadata: FakeSigningMetadata())
        activator = DeploymentActivator(
            controller: controller, dnsSettings: { [settings] in settings.dns }, activeProfile: { [settings] in settings.profile },
            publishProxySettings: { [settings, log] json in
                await settings.whileStoring?()
                settings.stored = json
                log.record("store settings")
            }, publishedProxySettings: { [settings] in settings.stored }, runningProxySettings: { [settings] in settings.running }, clock: clock)
    }

    /// A proxy that is on from before this launch: the controller knows its configuration and nothing of its settings.
    private func proxyFromAnEarlierLaunch() async throws {
        settings.stored = DeploymentActivator.json(try DNSProxySettings(appSettings: settings.dns))
        try settings.proxyTakesThem()
        dnsProxy.isConfigured = true
        dnsProxy.isEnabled = true
        await controller.refreshInstalledState()
        #expect(controller.dnsProxyConfigurationStep == .completed)
        #expect(controller.dnsProxySettings == nil)
    }

    /// Found in the test VM: the app was replaced while macOS waited, and said "Not Set Up" for good after the filter was allowed.
    @Test("a setup that waited for the person when the app was quit is finished once they have allowed it")
    func aSetupAllowedInALaterLaunchIsFinished() async throws {
        let identifier = ServiceNames.filterBundleIdentifier
        extensions.installed[identifier] = [ExtensionState(isEnabled: false, isUninstalling: false, isAwaitingUserApproval: true)]
        await activator.refreshState()
        await activator.refreshState()
        #expect(activator.state(of: .filterExtension) == .awaitingUserApproval && dnsProxy.saved.isEmpty)
        extensions.installed[identifier] = [ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false)]
        let refresh = Task { await activator.refreshState() }
        for _ in 0..<2 {
            await clock.waitForSleepers()
            clock.advance(by: 1)
        }
        await refresh.value
        #expect(activator.state(of: .filterExtension) == .active && activator.state(of: .dnsProxy) == .active)
        #expect(extensions.submitted.isEmpty, "macOS has it already")
    }

    @Test("parts that are off without having waited stay off")
    func partsThatAreOffStayOff() async {
        extensions.installed[ServiceNames.filterBundleIdentifier] = [ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false)]
        await activator.refreshState()
        #expect(activator.state(of: .filterExtension) == .turnedOff && activator.state(of: .dnsProxy) == .turnedOff)
    }

    /// macOS runs one DNS proxy at a time, so another app's takes the place of a proxy the person had turned on.
    @Test("a proxy that was turned on and that macOS no longer has on is said to have lost its place, and is not turned on again by itself")
    func aProxyThatLostItsPlaceSaysWhy() async throws {
        extensions.installed[ServiceNames.filterBundleIdentifier] = [ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false)]
        try await proxyFromAnEarlierLaunch()
        dnsProxy.isEnabled = false
        await activator.refreshState()
        await activator.refreshState()
        #expect(activator.state(of: .dnsProxy) == .unavailable(tr(DeploymentActivator.displacedProxy)))
        #expect(dnsProxy.saved.isEmpty)
    }

    @Test("a proxy that the person turned off here, or never turned on, is only turned off")
    func aProxyThatIsOffOnPurposeIsTurnedOff() async throws {
        extensions.installed[ServiceNames.filterBundleIdentifier] = [ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false)]
        dnsProxy.isConfigured = true
        await activator.refreshState()
        #expect(activator.state(of: .dnsProxy) == .turnedOff)
    }

    @Test("a restart of the DNS proxy switches it off and on, and its stored settings are never taken away")
    func restartingTheProxyKeepsItsSettings() async throws {
        extensions.installed[ServiceNames.filterBundleIdentifier] = [ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false)]
        try await proxyFromAnEarlierLaunch()
        let stored = settings.stored
        settings.whileStoring = { [settings] in #expect(settings.stored != nil) }
        let restart = Task { await activator.restart(.dnsProxy) }
        await clock.waitForSleepers()
        clock.advance(by: 1)
        #expect(await restart.value == .active)
        #expect(dnsProxy.disabledSaves == 1)
        #expect(dnsProxy.isEnabled)
        #expect(settings.stored == stored)
    }

    @Test("switching encryption on is stored for a proxy that was on before this launch, without touching its configuration")
    func switchingEncryptionOnReachesTheRunningProxy() async throws {
        try await proxyFromAnEarlierLaunch()
        #expect(activator.dnsSettingsAreApplied)
        settings.dns.enabled = true
        #expect(!activator.dnsSettingsAreApplied)
        #expect(await activator.applyDNSSettings())
        #expect(!activator.dnsSettingsAreApplied, "stored, but the proxy has not said it runs with them")
        try settings.proxyTakesThem()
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
        #expect(await activator.applyDNSSettings())
        #expect(settings.stored == DeploymentActivator.json(DNSProxySettings(source: .system)))
    }

    @Test("a proxy without stored settings gets them")
    func aProxyWithoutStoredSettingsGetsThem() async throws {
        try await proxyFromAnEarlierLaunch()
        settings.stored = nil
        settings.running = nil
        #expect(!activator.dnsSettingsAreApplied)
        #expect(await activator.applyDNSSettings())
        try settings.proxyTakesThem()
        #expect(activator.dnsSettingsAreApplied)
    }

    @Test("unchanged settings, and a profile switch alone, are not stored again")
    func unchangedSettingsAreNotStoredAgain() async throws {
        try await proxyFromAnEarlierLaunch()
        #expect(await activator.applyDNSSettings())
        settings.profile = "work"
        #expect(await activator.applyDNSSettings())
        settings.running = nil
        #expect(await activator.applyDNSSettings(), "right after a launch the proxy has not reported yet")
        #expect(log.index(of: "store settings") == nil)
        #expect(!activator.dnsSettingsAreApplied, "and nothing is claimed for it")
    }

    /// The first try can fail while the service is away: the app's own copy then looks as if everything were done.
    @Test("settings that are stored but not the ones the proxy runs with are sent again")
    func settingsTheProxyDoesNotRunAreSentAgain() async throws {
        try await proxyFromAnEarlierLaunch()
        settings.running = "another"
        #expect(await activator.applyDNSSettings())
        #expect(log.entries.filter { $0 == "store settings" }.count == 1)
    }

    @Test("a proxy turned off in System Settings is noticed, and does not count as running with the settings")
    func aProxyTurnedOffInSystemSettingsIsNoticed() async throws {
        try await proxyFromAnEarlierLaunch()
        dnsProxy.loadFailure = FakeFailure(message: "not now")
        await activator.refreshState()
        #expect(controller.dnsProxyConfigurationStep == .completed, "a configuration that cannot be read says nothing")
        dnsProxy.loadFailure = nil
        dnsProxy.isEnabled = false
        await activator.refreshState()
        #expect(controller.dnsProxyConfigurationStep == .idle)
        #expect(!activator.dnsSettingsAreApplied)
        dnsProxy.isEnabled = true
        await activator.refreshState()
        #expect(activator.dnsSettingsAreApplied)
    }

    @Test("a proxy that is off stays off")
    func aProxyThatIsOffStaysOff() async {
        settings.dns.enabled = true
        #expect(await !activator.applyDNSSettings())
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
        #expect(await !activator.applyDNSSettings())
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
        _ = await activator.applyDNSSettings()
        for _ in 0..<200 { await Task.yield() }
        #expect(dnsProxy.saved.isEmpty)
        #expect(!dnsProxy.isEnabled)
        #expect(controller.dnsProxyConfigurationStep == .idle)
    }
}
