import Clocks
import FileSystemPort
import Foundation

/// Where the app keeps its files. `OPENCONNECTION_STATE_DIR` moves them, for tests and smoke runs. Each function reads the switches it is
/// given, which are the process's unless a test hands in its own, so no test has to change the process environment.
public enum AppLocations {
    private static func base() -> URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("OpenConnection")
    }
    /// Where copies made before a restore are kept.
    public static func backupDirectory(switches: DevelopmentSwitches = .current) -> URL {
        if let dir = switches["OPENCONNECTION_STATE_DIR"] { return URL(fileURLWithPath: dir).appendingPathComponent("Backups") }
        return base().appendingPathComponent("Backups")
    }
    /// The note for the copy of the app that replaces this one (`RenewalNote`).
    static func renewalNote(switches: DevelopmentSwitches) -> URL {
        (switches["OPENCONNECTION_STATE_DIR"].map { URL(fileURLWithPath: $0) } ?? base()).appendingPathComponent("renewal.json")
    }
    /// All of it, and what macOS keeps for the app beside it: caches, web storage, the saved windows and the preferences. A moved state folder is all
    /// there is to a test or smoke run.
    static func traces(fileSystem: any FileSystem, bundle: String? = Bundle.main.bundleIdentifier, switches: DevelopmentSwitches) -> AppTraces {
        if let dir = switches["OPENCONNECTION_STATE_DIR"] { return AppTraces(folders: [URL(fileURLWithPath: dir)], preferences: nil, fileSystem: fileSystem) }
        var folders = [base()]
        if let bundle, let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            folders += ["Caches/\(bundle)", "HTTPStorages/\(bundle)", "Saved Application State/\(bundle).savedState"].map { library.appendingPathComponent($0) }
        }
        return AppTraces(folders: folders, preferences: bundle, fileSystem: fileSystem)
    }
    /// Default location for saved state.
    public static func persistence(
        fileSystem: any FileSystem, switches: DevelopmentSwitches = .current
    ) -> any ConfigurationPersisting {
        if let dir = switches["OPENCONNECTION_STATE_DIR"] {
            return JSONFilePersistence(url: URL(fileURLWithPath: dir).appendingPathComponent("configuration.json"), fileSystem: fileSystem)
        }
        return JSONFilePersistence(url: base().appendingPathComponent("configuration.json"), fileSystem: fileSystem)
    }
}

extension AppGraph {
    /// The graph of the running app. Call it once, from the app delegate: SwiftUI re-runs the App's body and the scene's initializer, and
    /// every graph built there would start its own polling connection. `clock` and `fileSystem` are the process's.
    /// `activatorFactory` builds the real system-extension controller. It is called only when the user asks to install or activate.
    /// `switches` are the process's, and are where the state folder and the first Settings pane come from.
    public static func live(
        clock: any WallClock, fileSystem: any FileSystem, activatorFactory: (@MainActor (AppGraph) -> any SystemExtensionActivating)? = nil,
        switches: DevelopmentSwitches = .current
    ) -> AppGraph {
        RegistrableDomain.loadBundledIfAvailable()
        let graph = AppGraph(
            ports: AppPorts(
                clock: clock, fileSystem: fileSystem, persistence: AppLocations.persistence(fileSystem: fileSystem, switches: switches),
                activator: StubSystemExtensionActivator(),
                nameLookup: SystemNameLookup(), updater: PackageUpdater.make(clock: clock, fileSystem: fileSystem),
                fetcher: UnavailableSubscriptionFetcher(), notifier: SystemNotifier(), hotKeyRegistrar: CarbonHotKeys(),
                adminAuthorizer: SystemAdminAuthorizer(), accessAuthorizer: TouchIDOrAdminAuthorizer(),
                backupVault: DirectoryBackupVault(directory: AppLocations.backupDirectory(switches: switches), fileSystem: fileSystem),
                destinationLogURL: DestinationLog.leftoverURL, process: LiveAppProcess(), renewalNoteURL: AppLocations.renewalNote(switches: switches),
                traces: AppLocations.traces(fileSystem: fileSystem, switches: switches),
                arguments: CommandLine.arguments, switches: switches))
        if let activatorFactory { graph.activation.setFactory { activatorFactory(graph) } }
        if let paneName = switches["OPENCONNECTION_SETTINGS_PANE"], let pane = SettingsPane(rawValue: paneName) {
            graph.navigator.settingsPane = pane
        }
        return graph
    }
}
