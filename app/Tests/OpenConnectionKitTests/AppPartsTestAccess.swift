import Clocks
import FileSystemPort
import Foundation
import PortsTestSupport
@testable import OpenConnectionKit

/// A hot-key registrar that registers nothing, for graphs whose test does not care about shortcuts.
@MainActor private final class NoHotKeys: HotKeyRegistering {
    var onTrigger: ((HotKeyAction) -> Void)?
    func register(_ action: HotKeyAction, combo: HotKeyCombo) -> Bool { true }
    func unregister(_ action: HotKeyAction) {}
}

/// A lookup that finds nothing and asks nobody.
struct NoNames: NameLookup {
    func finds(_ name: String) async -> Bool { false }
}

extension AppGraph {
    /// A graph from fakes: everything a test does not name is a placeholder that touches nothing outside the test. The clock is a manual one, the
    /// file system and the backup folder are in memory, and the notifier records: a test that wants the real thing says so.
    static func testing(
        persistence: any ConfigurationPersisting = InMemoryPersistence(), activator: (any SystemExtensionActivating)? = nil,
        nameLookup: any NameLookup = NoNames(), updater: any SoftwareUpdating = UnconfiguredUpdater(),
        fetcher: any SubscriptionFetching = UnavailableSubscriptionFetcher(), notifier: (any UserNotifying)? = nil,
        hotKeyRegistrar: (any HotKeyRegistering)? = nil,
        adminAuthorizer: any AdminAuthorizing = FixedAuthorizer(true), backupVault: (any BackupVaulting)? = nil, destinationLogURL: URL? = nil,
        clock: any WallClock = ManualClock(), fileSystem: any FileSystem = InMemoryFileSystem(), process: (any AppProcess)? = nil,
        arguments: [String] = [], switches: [String: String] = [:]
    ) -> AppGraph {
        AppGraph(
            ports: AppPorts(
                clock: clock, fileSystem: fileSystem, persistence: persistence, activator: activator ?? StubSystemExtensionActivator(), nameLookup: nameLookup,
                updater: updater, fetcher: fetcher, notifier: notifier ?? RecordingNotifier(), hotKeyRegistrar: hotKeyRegistrar ?? NoHotKeys(),
                adminAuthorizer: adminAuthorizer, accessAuthorizer: adminAuthorizer,
                backupVault: backupVault ?? DirectoryBackupVault(directory: URL(fileURLWithPath: "/oc-test/backups"), fileSystem: fileSystem),
                destinationLogURL: destinationLogURL, process: process ?? FakeAppProcess(),
                renewalNoteURL: URL(fileURLWithPath: "/oc-test/renewal.json"),
                traces: AppTraces(folders: [URL(fileURLWithPath: "/oc-test")], preferences: nil, fileSystem: fileSystem), arguments: arguments,
                switches: DevelopmentSwitches(switches)))
    }
}
