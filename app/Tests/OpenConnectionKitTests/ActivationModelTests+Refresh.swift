@testable import OpenConnectionKit
import Foundation
import Testing

/// After a relaunch the activation screen asks the activator what is installed instead of waiting for button presses.
extension ActivationModelTests {
    @MainActor private final class Reader: SystemExtensionActivating {
        var known: [ActivationComponent: ActivationState] = [:]
        var systemState: [ActivationComponent: ActivationState] = [.filterExtension: .active, .policyDaemon: .active]
        var refreshes = 0
        func state(of c: ActivationComponent) -> ActivationState { known[c] ?? .notInstalled }
        func refreshState() async {
            refreshes += 1
            known = systemState
        }
        func activate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func deactivate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll() async -> String { "" }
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
