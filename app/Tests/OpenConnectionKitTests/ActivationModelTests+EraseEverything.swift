import Foundation
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// Uninstall leaves the data unless the person asks for it to go too.
extension ActivationModelTests {
    @MainActor private final class Uninstaller: SystemExtensionActivating {
        var uninstalls = 0
        /// Runs while macOS would be asking about the removal.
        var meanwhile: (() async -> Void)?
        /// What was asked for besides the uninstall.
        private(set) var requests: [String] = []
        /// Whether macOS removes the extensions, without which the service stays.
        var extensionsGo = true
        /// Whether macOS takes the service out of its list when asked.
        var serviceGoes = true
        private(set) var serviceIsThere = true
        func state(of c: ActivationComponent) -> ActivationState { c == .policyDaemon && serviceIsThere ? .active : .notInstalled }
        func activate(_ c: ActivationComponent) async -> ActivationState {
            requests.append("activate")
            if c == .policyDaemon { serviceIsThere = true }
            return state(of: c)
        }
        func deactivate(_ c: ActivationComponent) async -> ActivationState {
            requests.append("deactivate")
            return .notInstalled
        }
        func restart(_ c: ActivationComponent) async -> ActivationState {
            requests.append("restart")
            return state(of: c)
        }
        func refreshState() async { requests.append("refresh") }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String {
            uninstalls += 1
            await meanwhile?()
            guard extensionsGo else { return "An extension stays." }
            if let reason = await beforeServiceLeaves?() { return reason }
            guard serviceGoes else { return "The service could not be removed." }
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
        let serviceFolder = URL(fileURLWithPath: "/oc-test/service")
        let places: DestinationLog
        let model: ActivationModel

        init() async throws {
            await backend.setPush(false)
            let store = makeStore()
            await store.attach(backend)
            try files.createDirectory(backup.deletingLastPathComponent(), mode: 0o700)
            files.seed(backup, Data([1]))
            places = DestinationLog(clock: ManualClock(), leftoverFile: folder.appendingPathComponent("destinations.csv"), fileSystem: files)
            // The CSV an older version left, next to the app's own files.
            files.seed(folder.appendingPathComponent("destinations.csv"), Data("process\n".utf8))
            model = ActivationModel(activator: uninstaller)
            model.eraser = UninstallEraser(
                history: HistoryEraser(mirror: store.mirror, destinations: places, dns: DNSDashboardModel(clock: ManualClock())),
                traces: AppTraces(folders: [folder], preferences: nil, fileSystem: files), serviceFolder: serviceFolder)
            try visit("first")
        }
        func visit(_ id: String) throws {
            let seen = Int64(1_800_000_000)
            places.show(places.records + [DestinationsScreenFakes.record("\(id).example", path: "/usr/bin/curl")])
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
        #expect(app.files.exists(app.folder.appendingPathComponent("destinations.csv")), "an older version's file stays unless erased")
        #expect(app.model.eraser?.hasErased == false)
    }

    @Test("an uninstall that erases everything leaves neither the service's data nor the app's")
    func anUninstallCanEraseEverything() async throws {
        let app = try await Fixture()
        app.uninstaller.meanwhile = { try? app.visit("second") }
        await app.model.uninstallAll(erasingEverything: true)
        #expect(await app.backend.removalOrders == 1)
        #expect(!app.model.hasLeftovers)
        #expect(app.places.records.isEmpty, "not even what was seen while macOS asked about the removal")
        #expect(!app.files.exists(app.folder.appendingPathComponent("destinations.csv")), "the older version's file goes with the erase")
        #expect(!app.files.exists(app.folder))
        #expect(app.model.uninstallResult == "Removed.")
        #expect(app.model.eraser?.hasErased == true)
    }

    /// The app keeps running while macOS asks for the password, so its buttons can be pressed.
    @Test("no part is started, stopped or replaced while an uninstall runs")
    func nothingElseHappensWhileAnUninstallRuns() async throws {
        let app = try await Fixture()
        app.uninstaller.meanwhile = {
            await app.model.activateRequired()
            await app.model.restart(.policyDaemon)
            await app.model.deactivate(.dnsProxy)
            await app.model.refreshFromSystem()
        }
        await app.model.uninstallAll()
        #expect(app.uninstaller.requests.isEmpty)
        #expect(!app.model.hasLeftovers)
        await app.model.activate(.policyDaemon)
        #expect(app.uninstaller.requests == ["activate"], "afterwards everything can be installed again")
    }

    @Test("the report of an uninstall goes once a part is turned on again")
    func theReportGoesWithANewInstallation() async throws {
        let app = try await Fixture()
        await app.model.uninstallAll()
        #expect(app.model.uninstallResult == "Removed.")
        await app.model.activate(.policyDaemon)
        #expect(app.model.uninstallResult == nil)
    }

    @Test("nothing is removed when the service cannot erase its data")
    func nothingIsRemovedWhenTheServiceCannotErase() async throws {
        let app = try await Fixture()
        await app.backend.refuseRemovalOrder("unauthorized", always: true)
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
        #expect(await app.backend.erases.isEmpty, "the history is still there too")
        #expect(app.places.records.count == 1)
        #expect(app.files.exists(app.backup))
        #expect(app.model.eraser?.hasErased == false)
        let text = refuses ? "The background service stays, because its data could not be erased. Uninstall again." : "An extension stays."
        #expect(app.model.uninstallResult?.hasPrefix(text) == true)
    }

    @Test("a service that macOS could not remove is told to keep its data, and the app keeps its files")
    func aServiceThatStaysKeepsItsData() async throws {
        let app = try await Fixture()
        app.uninstaller.serviceGoes = false
        await app.model.uninstallAll(erasingEverything: true)
        #expect(await app.backend.removalOrders == 1)
        #expect(await !app.backend.erasesOnRemoval, "stopping it for a restart would delete every rule")
        #expect(app.places.records.count == 1)
        #expect(app.files.exists(app.backup))
        #expect(app.model.eraser?.hasErased == false)
        #expect(app.model.uninstallResult == "The service could not be removed.")
    }

    @Test("data that is still there after the uninstall is named")
    func dataThatIsStillThereIsNamed() async throws {
        let app = try await Fixture()
        app.files.seed(app.serviceFolder.appendingPathComponent("configuration.enc"), Data([1]))
        await app.model.uninstallAll(erasingEverything: true)
        #expect(app.model.uninstallResult == "Removed. Some data could not be erased. It is still in: /oc-test/service")
        #expect(app.model.hasLeftovers, "shown as a problem")
    }

    @Test("what the app writes after a new installation stays when it quits")
    func whatIsWrittenAfterANewInstallationStays() async throws {
        let app = try await Fixture()
        await app.model.uninstallAll(erasingEverything: true)
        await app.model.activate(.policyDaemon)
        #expect(app.model.eraser?.hasErased == false)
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

    @Test("erasing the history from the app clears the service's list and an older destinations file, and what the app shows")
    func eraseFromTheAppClearsEverything() async throws {
        let files = InMemoryFileSystem()
        let csv = URL(fileURLWithPath: "/oc-test/OpenConnection/destinations.csv")
        let backend = FakeBackend()
        await backend.setPush(false)
        let graph = AppGraph.testing(activator: Uninstaller(), destinationLogURL: csv, fileSystem: files)
        await graph.store.attach(backend)
        files.seed(csv, Data("process\n".utf8))
        graph.destinations.show([DestinationsScreenFakes.record("a.example.com")])
        let result = await HistoryEraser(mirror: graph.store.mirror, destinations: graph.destinations, dns: graph.dns).erase()
        #expect(result != nil)
        #expect(await backend.erases.count == 1, "the service erases its own history")
        #expect(graph.destinations.records.isEmpty)
        #expect(!files.exists(csv), "the leftover file goes too")
    }
}
