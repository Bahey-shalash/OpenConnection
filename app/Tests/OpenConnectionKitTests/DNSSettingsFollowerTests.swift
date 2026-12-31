import Foundation
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Changed DNS settings reach the running DNS proxy, and the page says so only when they have. "Encrypt lookups" once showed "Active" while every
/// lookup went out readable, because nothing handed the switch to the proxy.
@MainActor
struct DNSSettingsFollowerTests {
    /// A proxy that takes the settings when it is told to, unless they are not valid, and says so at once unless `confirms` is off.
    private final class FakeProxy: SystemExtensionActivating {
        var proxy = ActivationState.active
        var takesSettings = true
        var confirms = true
        var onStateChange: (@MainActor () -> Void)?
        var dnsSettingsAreApplied = false
        private(set) var applications = 0
        func state(of component: ActivationComponent) -> ActivationState { component == .dnsProxy ? proxy : .notInstalled }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
        func applyDNSSettings() async -> Bool {
            applications += 1
            dnsSettingsAreApplied = takesSettings && confirms
            return takesSettings
        }
    }

    private let clock = ManualClock()
    private let proxy = FakeProxy()

    private func follower(hasServiceSettings: Bool = true) -> DNSSettingsFollower {
        DNSSettingsFollower(activation: ActivationModel(activator: proxy), clock: clock, hasServiceSettings: { hasServiceSettings })
    }
    private func finish(_ follower: DNSSettingsFollower) async {
        await clock.waitForSleepers()
        clock.advance(by: DNSSettingsFollower.pause)
        await until("the hand-over") { !follower.isApplying }
    }

    @Test("a change reaches the proxy after a short pause, and only then are the servers shown as in use")
    func aChangeReachesTheProxyAndIsShownOnlyThen() async {
        let follower = follower()
        follower.settingsMayHaveChanged()
        #expect(follower.status(isBackup: false, encrypting: true) == .applying)
        #expect(proxy.applications == 0)
        await finish(follower)
        #expect(proxy.applications == 1)
        #expect(follower.status(isBackup: false, encrypting: true) == .active)
        #expect(follower.status(isBackup: true, encrypting: true) == .idle)
    }

    @Test("an address being typed is handed over once")
    func aRunOfChangesIsHandedOverOnce() async {
        let follower = follower()
        for _ in 0..<5 { follower.settingsMayHaveChanged() }
        await finish(follower)
        for _ in 0..<50 { await Task.yield() }
        #expect(proxy.applications == 1)
    }

    @Test("settings the proxy did not take are shown as not applied")
    func settingsTheProxyDidNotTakeAreShownAsNotApplied() async {
        proxy.takesSettings = false
        let follower = follower()
        follower.settingsMayHaveChanged()
        await finish(follower)
        #expect(follower.status(isBackup: false, encrypting: true) == .notApplied)
    }

    /// The page once said "Active" when the settings had only been sent, although the service had not taken them.
    @Test("settings that were handed over count as in use only when the proxy says so")
    func handedOverIsNotInUse() async {
        proxy.confirms = false
        let follower = follower()
        follower.settingsMayHaveChanged()
        await clock.waitForSleepers()
        clock.advance(by: DNSSettingsFollower.pause)
        await until("the hand-over") { proxy.applications == 1 }
        await clock.waitForSleepers()
        #expect(follower.status(isBackup: false, encrypting: true) == .applying)
        proxy.dnsSettingsAreApplied = true
        #expect(follower.status(isBackup: false, encrypting: true) == .active)
        clock.advance(by: 0.5)
        await until("the end of the wait") { !follower.isApplying }
    }

    @Test("a proxy that never says it runs with the settings is not waited for without end")
    func aSilentProxyIsShownAsNotApplied() async {
        proxy.confirms = false
        let follower = follower()
        follower.settingsMayHaveChanged()
        await clock.waitForSleepers()
        clock.advance(by: DNSSettingsFollower.pause)
        await until("the hand-over") { proxy.applications == 1 }
        await until("the end of the wait") {
            clock.advance(by: 1)
            return !follower.isApplying
        }
        #expect(follower.status(isBackup: false, encrypting: true) == .notApplied)
        #expect(clock.uptime() >= DNSSettingsFollower.patience)
        #expect(proxy.applications == 1)
    }

    @Test("a proxy that was just turned on is waited for, not shown as refusing the settings")
    func aProxyJustTurnedOnIsWaitedFor() async {
        proxy.proxy = .turnedOff
        proxy.confirms = false
        let model = ActivationModel(activator: proxy)
        let follower = DNSSettingsFollower(activation: model, clock: clock, hasServiceSettings: { true })
        #expect(!follower.isApplying)
        proxy.proxy = .active
        model.refresh()
        #expect(follower.status(isBackup: false, encrypting: true) == .applying)
        follower.settingsMayHaveChanged()
        await finishWhenConfirmed(follower)
    }
    private func finishWhenConfirmed(_ follower: DNSSettingsFollower) async {
        proxy.confirms = true
        await finish(follower)
        #expect(follower.status(isBackup: false, encrypting: true) == .active)
    }

    @Test("without encryption, or while the proxy is off, no server is shown as in use")
    func withoutEncryptionOrProxyNoServerIsInUse() {
        proxy.dnsSettingsAreApplied = true
        #expect(follower().status(isBackup: false, encrypting: false) == .inactive)
        proxy.proxy = .turnedOff
        #expect(follower().status(isBackup: false, encrypting: true) == .inactive)
    }

    @Test("settings kept only by the app are not handed over: the proxy reads the service's")
    func settingsKeptOnlyByTheAppAreNotHandedOver() async {
        let follower = follower(hasServiceSettings: false)
        follower.settingsMayHaveChanged()
        for _ in 0..<50 { await Task.yield() }
        #expect(!follower.isApplying)
        #expect(clock.sleeperCount == 0)
        #expect(proxy.applications == 0)
    }

    @Test("the settings store tells of a DNS change and of nothing else")
    func theStoreTellsOfADNSChangeOnly() {
        let store = SettingsStore(AppSettings())
        var told = 0
        store.onDNSChange = { told += 1 }
        store.settings.dns.enabled = true
        store.settings.dns.enabled = true
        store.settings.dnsProxy = "{}"
        store.settings.monitor.recordHistory.toggle()
        #expect(told == 1)
    }

    @Test("a switch in the app's settings reaches the proxy through the graph once the service is attached")
    func aSwitchReachesTheProxyThroughTheGraph() async {
        let model = AppGraph.testing(activator: proxy, clock: clock)
        await model.store.attach(FakeBackend())
        model.store.settings.dns.enabled = true
        #expect(model.dnsSettings.isApplying)
        await until("the proxy to get the settings") {
            clock.advance(by: DNSSettingsFollower.pause)
            return proxy.applications > 0
        }
        #expect(proxy.applications == 1)
    }

    @Test("while the active profile uses its own server, that one is shown as in use and not the servers for every profile")
    func onlyTheServersInUseAreShownAsActive() async {
        let follower = follower()
        follower.settingsMayHaveChanged()
        await finish(follower)
        var dns = DNSSettings()
        dns.enabled = true
        dns.setMode(.ownResolver, forProfile: "work")
        func status(_ profile: String?, isBackup: Bool = false, active: String?) -> ResolverStatus? {
            follower.status(isBackup: isBackup, profile: profile, in: dns, activeProfileID: active)
        }
        #expect(status(nil, active: "work") == .inactive && status(nil, isBackup: true, active: "work") == .inactive)
        #expect(status("work", active: "work") == .active)
        #expect(status(nil, active: nil) == .active && status(nil, isBackup: true, active: "home") == .idle)
        #expect(status("work", active: nil) == nil)
    }
}
