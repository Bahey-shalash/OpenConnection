import XCTest
@testable import OpenConnectionKit

/// After a relaunch the activation screen asks the activator what is installed instead of waiting for button presses.
@MainActor final class ActivationRefreshTests: XCTestCase {
    @MainActor final class Reader: SystemExtensionActivating {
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
    func testRefreshFromSystemShowsAlreadyActiveComponents() async {
        let reader = Reader()
        let m = ActivationModel(activator: reader)
        XCTAssertEqual(m.state(.filterExtension), .notInstalled, "nothing is known right after launch")
        await m.refreshFromSystem()
        XCTAssertEqual(reader.refreshes, 1)
        XCTAssertEqual(m.state(.filterExtension), .active)
        XCTAssertEqual(m.state(.policyDaemon), .active)
        XCTAssertEqual(m.state(.dnsProxy), .notInstalled)
        reader.systemState[.dnsProxy] = .active
        await m.refreshFromSystem()
        XCTAssertEqual(m.state(.dnsProxy), .active, "a second refresh picks up later changes")
        XCTAssertTrue(m.canRunFilter)
    }
    func testRefreshCreatesDeferredControllerWithoutInstalling() async {
        let reader = Reader()
        var built = 0
        let m = ActivationModel(
            activator: StubSystemExtensionActivator(),
            factory: {
                built += 1
                return reader
            })
        XCTAssertTrue(m.hasDeferredController)
        await m.refreshFromSystem()
        XCTAssertEqual(built, 1)
        XCTAssertFalse(m.hasDeferredController)
        XCTAssertEqual(m.state(.filterExtension), .active)
        await m.refreshFromSystem()
        XCTAssertEqual(built, 1, "the controller is built once")
    }
}
