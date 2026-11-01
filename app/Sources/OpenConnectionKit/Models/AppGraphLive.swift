import Clocks
import FileSystemPort
import Foundation

/// Where the app keeps its files. `OPENCONNECTION_STATE_DIR` moves them, for tests and smoke runs.
public enum AppLocations {
    private static func base() -> URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("OpenConnection")
    }
    /// Where copies made before a restore are kept.
    public static func backupDirectory() -> URL {
        if let dir = ProcessInfo.processInfo.environment["OPENCONNECTION_STATE_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("Backups") }
        return base().appendingPathComponent("Backups")
    }
    /// Default location for saved state.
    public static func persistence(fileSystem: any FileSystem) -> any ConfigurationPersisting {
        if let dir = ProcessInfo.processInfo.environment["OPENCONNECTION_STATE_DIR"] {
            return JSONFilePersistence(url: URL(fileURLWithPath: dir).appendingPathComponent("configuration.json"), fileSystem: fileSystem)
        }
        return JSONFilePersistence(url: base().appendingPathComponent("configuration.json"), fileSystem: fileSystem)
    }
}

extension AppGraph {
    /// The graph of the running app. Call it once, from the app delegate: SwiftUI re-runs the App's body and the scene's initializer, and
    /// every graph built there would start its own polling connection. `clock` and `fileSystem` are the process's.
    /// `activatorFactory` builds the real system-extension controller. It is called only when the user asks to install or activate.
    public static func live(
        clock: any WallClock, fileSystem: any FileSystem, activatorFactory: (@MainActor (AppGraph) -> any SystemExtensionActivating)? = nil
    ) -> AppGraph {
        RegistrableDomain.loadBundledIfAvailable()
        let graph = AppGraph(
            ports: AppPorts(
                clock: clock, fileSystem: fileSystem, persistence: AppLocations.persistence(fileSystem: fileSystem), activator: StubSystemExtensionActivator(),
                dnsTester: UnavailableDNSLookupTester(), updater: PackageUpdater.make(clock: clock, fileSystem: fileSystem),
                fetcher: UnavailableSubscriptionFetcher(), notifier: SystemNotifier(), hotKeyRegistrar: CarbonHotKeys(),
                adminAuthorizer: SystemAdminAuthorizer(),
                backupVault: DirectoryBackupVault(directory: AppLocations.backupDirectory(), fileSystem: fileSystem),
                destinationLogURL: DestinationLog.defaultURL))
        if let activatorFactory { graph.activation.setFactory { activatorFactory(graph) } }
        if let paneName = ProcessInfo.processInfo.environment["OPENCONNECTION_SETTINGS_PANE"], let pane = SettingsPane(rawValue: paneName) {
            graph.navigator.settingsPane = pane
        }
        return graph
    }
}
