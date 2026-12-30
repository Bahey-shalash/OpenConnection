import Clocks
import FileSystemPort
import Foundation

/// Where the app keeps its files. `OPENCONNECTION_STATE_DIR` moves them, for tests and smoke runs. Each function reads the environment it is
/// given, which is the process's unless a test hands in its own, so no test has to change the process environment.
public enum AppLocations {
    private static func base() -> URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("OpenConnection")
    }
    /// Where copies made before a restore are kept.
    public static func backupDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment["OPENCONNECTION_STATE_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("Backups") }
        return base().appendingPathComponent("Backups")
    }
    /// The note for the copy of the app that replaces this one (`RenewalNote`).
    static func renewalNote(environment: [String: String]) -> URL {
        (environment["OPENCONNECTION_STATE_DIR"].map { URL(fileURLWithPath: $0) } ?? base()).appendingPathComponent("renewal.json")
    }
    /// Default location for saved state.
    public static func persistence(
        fileSystem: any FileSystem, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> any ConfigurationPersisting {
        if let dir = environment["OPENCONNECTION_STATE_DIR"] {
            return JSONFilePersistence(url: URL(fileURLWithPath: dir).appendingPathComponent("configuration.json"), fileSystem: fileSystem)
        }
        return JSONFilePersistence(url: base().appendingPathComponent("configuration.json"), fileSystem: fileSystem)
    }
}

extension AppGraph {
    /// The graph of the running app. Call it once, from the app delegate: SwiftUI re-runs the App's body and the scene's initializer, and
    /// every graph built there would start its own polling connection. `clock` and `fileSystem` are the process's.
    /// `activatorFactory` builds the real system-extension controller. It is called only when the user asks to install or activate.
    /// `environment` is the process's, and is where the state folder and the first Settings pane come from.
    public static func live(
        clock: any WallClock, fileSystem: any FileSystem, activatorFactory: (@MainActor (AppGraph) -> any SystemExtensionActivating)? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppGraph {
        RegistrableDomain.loadBundledIfAvailable()
        let graph = AppGraph(
            ports: AppPorts(
                clock: clock, fileSystem: fileSystem, persistence: AppLocations.persistence(fileSystem: fileSystem, environment: environment),
                activator: StubSystemExtensionActivator(),
                nameLookup: SystemNameLookup(), updater: PackageUpdater.make(clock: clock, fileSystem: fileSystem),
                fetcher: UnavailableSubscriptionFetcher(), notifier: SystemNotifier(), hotKeyRegistrar: CarbonHotKeys(),
                adminAuthorizer: SystemAdminAuthorizer(), accessAuthorizer: TouchIDOrAdminAuthorizer(),
                backupVault: DirectoryBackupVault(directory: AppLocations.backupDirectory(environment: environment), fileSystem: fileSystem),
                destinationLogURL: DestinationLog.defaultURL, process: LiveAppProcess(), renewalNoteURL: AppLocations.renewalNote(environment: environment),
                arguments: CommandLine.arguments, environment: environment))
        if let activatorFactory { graph.activation.setFactory { activatorFactory(graph) } }
        if let paneName = environment["OPENCONNECTION_SETTINGS_PANE"], let pane = SettingsPane(rawValue: paneName) {
            graph.navigator.settingsPane = pane
        }
        return graph
    }
}
