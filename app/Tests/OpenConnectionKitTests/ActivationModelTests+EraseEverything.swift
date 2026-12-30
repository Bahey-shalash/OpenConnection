import Foundation
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// Uninstall leaves the data unless the person asks for it to go too.
extension ActivationModelTests {
    @MainActor private final class Uninstaller: SystemExtensionActivating {
        var uninstalls = 0
        /// Runs while macOS would be asking about the removal.
        var meanwhile: (() -> Void)?
        /// Whether macOS removes the extensions, without which the service stays.
        var extensionsGo = true
        private(set) var serviceIsThere = true
        func state(of c: ActivationComponent) -> ActivationState { c == .policyDaemon && serviceIsThere ? .active : .notInstalled }
        func activate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func deactivate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String {
            uninstalls += 1
            meanwhile?()
            guard extensionsGo else { return "An extension stays." }
            if let reason = await beforeServiceLeaves?() { return reason }
            serviceIsThere = false
            return "Removed."
        }
    }

    /// An app with one place in its list, a backup, and a service that answers.
    @MainActor private struct Fixture {
        let backend = FakeBackend()
        let uninstaller = Uninstaller()
        let files = InMemoryFileSystem()
        let folder = URL(fileURLWithPath: "/oc-test/app")
        let backup = URL(fileURLWithPath: "/oc-test/app/Backups/one.json")
        let places: DestinationLog
        let model: ActivationModel

        init() async throws {
            await backend.setPush(false)
            let store = makeStore()
            await store.attach(backend)
            try files.createDirectory(backup.deletingLastPathComponent(), mode: 0o700)
            files.seed(backup, Data([1]))
            places = DestinationLog(fileURL: folder.appendingPathComponent("destinations.csv"), clock: ManualClock(), fileSystem: files)
            model = ActivationModel(activator: uninstaller)
            model.eraser = UninstallEraser(
                history: HistoryEraser(mirror: store.mirror, destinations: places, dns: DNSDashboardModel(clock: ManualClock())),
                traces: AppTraces(folders: [folder], preferences: nil, fileSystem: files))
            try visit("first")
        }
        func visit(_ id: String) throws {
            let seen = Int64(1_800_000_000)
            places.merge([
                MonitorConnection(
                    traffic: try FakeTraffic.row(id, process: "/usr/bin/curl", host: "\(id).example", domain: "\(id).example", lastSeen: seen))
            ])
        }
    }

    @Test("an uninstall keeps the data unless asked")
    func anUninstallKeepsTheDataUnlessAsked() async throws {
        let app = try await Fixture()
        await app.model.uninstallAll()
        #expect(app.uninstaller.uninstalls == 1)
        #expect(await app.backend.erases.isEmpty)
        #expect(await app.backend.removalOrders == 0)
        #expect(app.places.records.count == 1)
        #expect(app.files.exists(app.backup))
        #expect(app.model.eraser?.hasErased == false)
    }

    @Test("an uninstall that erases everything leaves neither the service's data nor the app's")
    func anUninstallCanEraseEverything() async throws {
        let app = try await Fixture()
        app.uninstaller.meanwhile = { try? app.visit("second") }
        await app.model.uninstallAll(erasingEverything: true)
        #expect(await app.backend.erases == [false])
        #expect(await app.backend.removalOrders == 1)
        #expect(app.places.records.isEmpty, "not even what was seen while macOS asked about the removal")
        #expect(!app.files.exists(app.folder))
        #expect(app.model.uninstallResult == "Removed.")
        #expect(app.model.eraser?.hasErased == true)
    }

    @Test("nothing is removed when the service cannot erase its data")
    func nothingIsRemovedWhenTheServiceCannotErase() async throws {
        let app = try await Fixture()
        await app.backend.refuseErase("unauthorized")
        await app.model.uninstallAll(erasingEverything: true)
        #expect(app.uninstaller.uninstalls == 0)
        #expect(app.places.records.count == 1)
        #expect(app.files.exists(app.backup))
        #expect(app.model.uninstallResult?.hasPrefix("Nothing was removed, because the data could not be erased.") == true)
        #expect(!app.model.uninstalling)
    }

    @Test("the app keeps its files while the service stays", arguments: [true, false])
    func theAppKeepsItsFilesWhileTheServiceStays(refuses: Bool) async throws {
        let app = try await Fixture()
        if refuses { await app.backend.refuseRemovalOrder("unauthorized") } else { app.uninstaller.extensionsGo = false }
        await app.model.uninstallAll(erasingEverything: true)
        #expect(await app.backend.removalOrders == 0)
        #expect(app.files.exists(app.backup))
        #expect(app.model.eraser?.hasErased == false)
        let text = refuses ? "The background service stays, because its data could not be erased. Uninstall again." : "An extension stays."
        #expect(app.model.uninstallResult?.hasPrefix(text) == true)
    }

    @Test("after everything was erased the app writes nothing when it quits")
    func theAppWritesNothingAfterEverythingWasErased() async throws {
        let uninstaller = Uninstaller()
        let files = InMemoryFileSystem()
        let graph = AppGraph.testing(activator: uninstaller, destinationLogURL: URL(fileURLWithPath: "/oc-test/destinations.csv"), fileSystem: files)
        await graph.store.attach(FakeBackend())
        await graph.activation.uninstallAll(erasingEverything: true)
        #expect(graph.activation.eraser?.hasErased == true)
        #expect(graph.hasUnfinishedWork, "a new copy of the app would write files again")
        files.seed(URL(fileURLWithPath: "/oc-test/configuration.json"), Data([1]))
        graph.lifecycle.willTerminate()
        #expect(files.paths.filter { $0.hasPrefix("/oc-test") }.isEmpty)
    }
}
