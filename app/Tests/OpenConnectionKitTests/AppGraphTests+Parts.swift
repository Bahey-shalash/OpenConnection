import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// A part that stops or stays on against the person's wish, as every page shows it.
extension AppGraphTests {
    /// Says what macOS lists, which changes without a word.
    private final class ListedParts: SystemExtensionActivating {
        var proxy = ActivationState.active
        private var seen = ActivationState.active
        func refreshState() async { seen = proxy }
        func state(of component: ActivationComponent) -> ActivationState { component == .dnsProxy ? seen : .active }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }
    /// With the DNS proxy off since an hour, Home said "Partly Protected" and the sidebar and the Blocking page nothing, until someone opened System.
    @Test("a part that stops while the app runs is seen on every page, and so is its return")
    func stoppedPartIsSeenEverywhere() async throws {
        let parts = ListedParts()
        let graph = AppGraph.testing(activator: parts)
        graph.store.settings.dns.enabled = true
        let backend = FakeBackend()
        func say(proxyConnected: Bool) async {
            await backend.setVerification(
                FilterVerificationStatus(
                    enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: true, dnsProxyConnected: proxyConnected))
            await graph.store.mirror.refreshStatus()
        }
        await say(proxyConnected: true)
        await graph.store.attach(backend)
        await say(proxyConnected: true)
        #expect(graph.activation.allRun(protection: graph.controls.protection))

        parts.proxy = .turnedOff
        await say(proxyConnected: false)
        #expect(!graph.activation.allRun(protection: graph.controls.protection), "before macOS was asked too")
        await until("macOS is asked") { graph.activation.state(.dnsProxy) == .turnedOff }
        #expect(graph.home.explanation == ProtectionState.namesUnchecked.detail)
        parts.proxy = .unavailable("Another app's has taken its place.")
        await graph.activation.refreshFromSystem()
        #expect(graph.home.explanation == ProtectionState.namesUnchecked.detail + " Another app's has taken its place.")

        parts.proxy = .active
        await say(proxyConnected: true)
        await until("macOS is asked again") { graph.activation.state(.dnsProxy).isActive }
    }

    /// A filter that macOS lists as on and does not switch off while `refuses`.
    private final class StubbornFilter: SystemExtensionActivating {
        var refuses = true
        private var isOn = true
        func state(of component: ActivationComponent) -> ActivationState { isOn || component != .filterExtension ? .active : .turnedOff }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState {
            if refuses { return .failed("No permission.") }
            isOn = false
            return .turnedOff
        }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }
    /// The app said "Your Mac is not protected" then and took the button away, while every connection was still blocked.
    @Test("when the filter cannot be switched off, the app goes on saying that everything is blocked, and says why")
    func filterThatCannotBeSwitchedOffStillBlocks() async {
        let filter = StubbornFilter()
        let graph = AppGraph.testing(activator: filter)
        graph.controls.operationMode = .silentDeny
        #expect(graph.controls.isHeldClosed)

        await graph.controls.letEverythingThrough()
        #expect(graph.controls.isHeldClosed && graph.activation.state(.filterExtension).isActive)
        #expect(graph.controls.notice?.contains("No permission.") == true)
        #expect(graph.history.said?.text == graph.controls.notice)

        filter.refuses = false
        await graph.controls.letEverythingThrough()
        #expect(!graph.controls.isHeldClosed && graph.controls.notice == nil)
    }
}
