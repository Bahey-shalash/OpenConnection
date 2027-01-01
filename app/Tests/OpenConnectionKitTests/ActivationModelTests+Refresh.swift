@testable import OpenConnectionKit
import Foundation
import PortsTestSupport
import Testing

/// After a relaunch the activation screen asks the activator what is installed instead of waiting for button presses.
extension ActivationModelTests {
    @MainActor private final class Reader: SystemExtensionActivating {
        var known: [ActivationComponent: ActivationState] = [:]
        var systemState: [ActivationComponent: ActivationState] = [.filterExtension: .active, .policyDaemon: .active]
        var refreshes = 0
        var settingsOpened = 0
        func openApprovalSettings() { settingsOpened += 1 }
        var onStateChange: (@MainActor () -> Void)?
        func state(of c: ActivationComponent) -> ActivationState { known[c] ?? .notInstalled }
        func refreshState() async {
            refreshes += 1
            known = systemState
        }
        func activate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func deactivate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }

    @Test("after an uninstall that failed, a component that is still there is not shown as not installed")
    func failedUninstallIsNotShownAsNotInstalled() async {
        let reader = Reader()
        reader.known = [.filterExtension: .active]
        let m = ActivationModel(activator: StubSystemExtensionActivator(), factory: { reader })
        await m.uninstallAll()
        #expect(m.state(.filterExtension) == .active)
        #expect(m.state(.policyDaemon) == .notInstalled)
        #expect(m.hasLeftovers, "the result is shown as a problem")
        reader.known = [:]
        await m.uninstallAll()
        #expect(!m.hasLeftovers)
    }

    @Test("a state that changes after the request returned reaches the screen")
    func aStateThatChangesLaterReachesTheScreen() async {
        let reader = Reader()
        let m = ActivationModel(activator: StubSystemExtensionActivator(), factory: { reader })
        await m.activate(.filterExtension)
        #expect(m.state(.filterExtension) == .notInstalled)
        reader.known = [.filterExtension: .active]
        reader.onStateChange?()
        #expect(m.state(.filterExtension) == .active, "macOS finished after the user approved it")
    }

    @Test("the button on a part that waits for approval opens the place where macOS asks for it")
    func waitingForApprovalLeadsToSystemSettings() async {
        let reader = Reader()
        reader.systemState = [.dnsProxy: .awaitingUserApproval]
        let m = ActivationModel(activator: StubSystemExtensionActivator(), factory: { reader })
        await m.refreshFromSystem()
        #expect(m.state(.dnsProxy) == .awaitingUserApproval)
        m.openApprovalSettings()
        #expect(reader.settingsOpened == 1)
    }

    /// Seen on a Mac: the person allowed the service in System Settings and stayed there, and the page went on waiting.
    @Test("an approval is noticed without the app being brought to the front, and only while something waits")
    func anApprovalIsNoticedByItself() async {
        let reader = Reader()
        reader.systemState = [.policyDaemon: .awaitingUserApproval]
        let m = ActivationModel(activator: reader)
        let clock = ManualClock()
        m.clock = clock
        await m.refreshFromSystem()
        let watch = Task { await m.noticeApproval() }
        reader.systemState = [.policyDaemon: .active]
        for _ in 0..<2 {
            await clock.waitForSleepers()
            clock.advance(by: 2)
        }
        await clock.waitForSleepers()
        #expect(m.state(.policyDaemon) == .active)
        #expect(reader.refreshes == 2)
        watch.cancel()
        await watch.value
    }

    @Test("a refresh from the system shows the components that are already active")
    func refreshFromSystemShowsComponentsAlreadyActive() async {
        let reader = Reader()
        let m = ActivationModel(activator: reader)
        #expect(m.state(.filterExtension) == .notInstalled, "nothing is known right after launch")
        await m.refreshFromSystem()
        #expect(reader.refreshes == 1)
        #expect(m.state(.filterExtension) == .active)
        #expect(m.state(.policyDaemon) == .active)
        #expect(m.state(.dnsProxy) == .notInstalled)
        reader.systemState[.dnsProxy] = .active
        await m.refreshFromSystem()
        #expect(m.state(.dnsProxy) == .active, "a second refresh picks up later changes")
        #expect(m.canRunFilter)
    }

    @Test("a refresh builds the deferred controller once and installs nothing")
    func refreshBuildsTheDeferredControllerOnceAndInstallsNothing() async {
        let reader = Reader()
        var built = 0
        let m = ActivationModel(
            activator: StubSystemExtensionActivator(),
            factory: {
                built += 1
                return reader
            })
        #expect(m.hasDeferredController)
        await m.refreshFromSystem()
        #expect(built == 1)
        #expect(!m.hasDeferredController)
        #expect(m.state(.filterExtension) == .active)
        await m.refreshFromSystem()
        #expect(built == 1, "the controller is built once")
    }
}
