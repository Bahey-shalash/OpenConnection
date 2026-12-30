import Foundation
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// Uninstall leaves the history unless the person asks for it to go too.
extension ActivationModelTests {
    @MainActor private final class Uninstaller: SystemExtensionActivating {
        var uninstalls = 0
        /// Runs while macOS would be asking about the removal.
        var meanwhile: (() -> Void)?
        func state(of c: ActivationComponent) -> ActivationState { .notInstalled }
        func activate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func deactivate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll() async -> String {
            uninstalls += 1
            meanwhile?()
            return "Removed."
        }
    }

    @Test("an uninstall takes the history along only when asked, and removes nothing when it cannot")
    func uninstallTakesTheHistoryAlongOnlyWhenAsked() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        let files = InMemoryFileSystem()
        let places = DestinationLog(fileURL: URL(fileURLWithPath: "/oc-test/destinations.csv"), clock: ManualClock(), fileSystem: files)
        let seen = Int64(1_800_000_000)
        func visit(_ id: String) throws -> MonitorConnection {
            MonitorConnection(traffic: try FakeTraffic.row(id, process: "/usr/bin/curl", host: "\(id).example", domain: "\(id).example", lastSeen: seen))
        }
        places.merge([try visit("first")])
        let uninstaller = Uninstaller()
        let model = ActivationModel(activator: uninstaller)
        model.historyEraser = HistoryEraser(mirror: store.mirror, destinations: places, dns: DNSDashboardModel(clock: ManualClock()))

        await model.uninstallAll()
        #expect(uninstaller.uninstalls == 1)
        #expect(await backend.erases.isEmpty)
        #expect(places.records.count == 1, "the plain uninstall leaves the history")

        let second = try visit("second")
        uninstaller.meanwhile = { places.merge([second]) }
        await model.uninstallAll(erasingHistory: true)
        #expect(uninstaller.uninstalls == 2)
        #expect(await backend.erases == [false])
        #expect(places.records.isEmpty, "not even what was seen while macOS asked about the removal")
        #expect(model.uninstallResult == "Removed.")

        await backend.refuseErase("unauthorized")
        places.merge([try visit("third")])
        await model.uninstallAll(erasingHistory: true)
        #expect(uninstaller.uninstalls == 2, "nothing is removed")
        #expect(places.records.count == 1)
        #expect(model.uninstallResult?.hasPrefix("The history could not be erased, so nothing was removed.") == true)
        #expect(!model.uninstalling)
    }
}
