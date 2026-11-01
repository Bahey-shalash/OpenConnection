import Clocks
import FileSystemPort
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
@testable import OpenConnectionKit

/// A hot-key registrar that registers nothing, for graphs whose test does not care about shortcuts.
@MainActor private final class NoHotKeys: HotKeyRegistering {
    var onTrigger: ((HotKeyAction) -> Void)?
    func register(_ action: HotKeyAction, combo: HotKeyCombo) -> Bool { true }
    func unregister(_ action: HotKeyAction) {}
}

extension AppGraph {
    /// A graph from fakes: everything a test does not name is a placeholder that touches nothing outside the test.
    static func testing(
        persistence: any ConfigurationPersisting = InMemoryPersistence(), activator: (any SystemExtensionActivating)? = nil,
        dnsTester: any DNSLookupTesting = UnavailableDNSLookupTester(), updater: any SoftwareUpdating = UnconfiguredUpdater(),
        fetcher: any SubscriptionFetching = UnavailableSubscriptionFetcher(), notifier: (any UserNotifying)? = nil,
        hotKeyRegistrar: (any HotKeyRegistering)? = nil,
        adminAuthorizer: any AdminAuthorizing = FixedAuthorizer(true), backupVault: (any BackupVaulting)? = nil, destinationLogURL: URL? = nil,
        clock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem()
    ) -> AppGraph {
        AppGraph(
            ports: AppPorts(
                clock: clock, fileSystem: fileSystem, persistence: persistence, activator: activator ?? StubSystemExtensionActivator(), dnsTester: dnsTester,
                updater: updater, fetcher: fetcher, notifier: notifier ?? RecordingNotifier(), hotKeyRegistrar: hotKeyRegistrar ?? NoHotKeys(),
                adminAuthorizer: adminAuthorizer,
                backupVault: backupVault ?? DirectoryBackupVault(directory: AppLocations.backupDirectory(), fileSystem: fileSystem),
                destinationLogURL: destinationLogURL))
    }
}

/// What the tests reach that only tests need. Production code goes to the parts themselves.
extension AppModel {
    convenience init(
        persistence: any ConfigurationPersisting = InMemoryPersistence(), activator: (any SystemExtensionActivating)? = nil,
        dnsTester: any DNSLookupTesting = UnavailableDNSLookupTester(), updater: any SoftwareUpdating = UnconfiguredUpdater(),
        fetcher: any SubscriptionFetching = UnavailableSubscriptionFetcher(), notifier: (any UserNotifying)? = nil,
        hotKeyRegistrar: (any HotKeyRegistering)? = nil,
        adminAuthorizer: any AdminAuthorizing = FixedAuthorizer(true), backupVault: (any BackupVaulting)? = nil, destinationLogURL: URL? = nil,
        clock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem()
    ) {
        self.init(
            graph: .testing(
                persistence: persistence, activator: activator, dnsTester: dnsTester, updater: updater, fetcher: fetcher, notifier: notifier,
                hotKeyRegistrar: hotKeyRegistrar, adminAuthorizer: adminAuthorizer, backupVault: backupVault, destinationLogURL: destinationLogURL,
                clock: clock,
                fileSystem: fileSystem))
    }
    @discardableResult func start(activating components: [ActivationComponent] = []) -> Bool { graph.lifecycle.start(activating: components) }
    var backgroundTasksRunning: Bool { graph.lifecycle.backgroundTasksRunning }
    var router: RoutingPromptSource { graph.router }
    var updateStatus: String? { updates.statusText }
    var linkMessage: String? { graph.navigator.linkMessage }
    func installActivatorFactory(_ factory: @escaping @MainActor () -> any SystemExtensionActivating) { activation.setFactory(factory) }
    static func defaultPersistence(fileSystem: any FileSystem = LiveFileSystem()) -> any ConfigurationPersisting {
        AppLocations.persistence(fileSystem: fileSystem)
    }
    static func defaultBackupDirectory() -> URL { AppLocations.backupDirectory() }
}

extension RuleStore {
    static func decodeEnvelope(_ data: Data) throws -> SettingsEnvelope { try SettingsEnvelope.decode(data) }
    func commit(_ candidate: Policy, profiles newProfiles: [Profile]? = nil) throws { try repository.commit(candidate, profiles: newProfiles) }
    func reloadConfiguration() async { await mirror.reloadConfiguration() }
    func scheduleSettingsPush() { mirror.settingsSync.schedule() }
    var settingsPushTask: Task<Void, Never>? { mirror.settingsSync.task }
    var pendingOps: [ConfigurationOperation] { mirror.pendingOps }
    var flushing: Bool { mirror.flushing.busy }
    var lastPushSequence: UInt64? { mirror.lastPushSequence }
}

extension AlertCoordinator {
    static func describe(_ error: any Error, serviceStores: Bool) -> String { AlertAnswering.describe(error, serviceStores: serviceStores) }
}

extension MonitorScreenModel {
    var source: (any HistorySource)? {
        get { feed.source }
        set { feed.source = newValue }
    }
    var trafficSource: (any TrafficSource)? {
        get { feed.trafficSource }
        set { feed.trafficSource = newValue }
    }
    var onRuleUse: (([String: Date]) -> Void)? {
        get { feed.onRuleUse }
        set { feed.onRuleUse = newValue }
    }
    var onConnections: (([MonitorConnection]) -> Void)? {
        get { feed.onConnections }
        set { feed.onConnections = newValue }
    }
    var blocklistRuleIDs: () -> Set<String> {
        get { feed.blocklistRuleIDs }
        set { feed.blocklistRuleIDs = newValue }
    }
    var locate: ((String) -> TrafficLocation?)? {
        get { feed.locate }
        set { feed.locate = newValue }
    }
    var idleFullRefresh: TimeInterval {
        get { feed.idleFullRefresh }
        set { feed.idleFullRefresh = newValue }
    }
    var watchers: Int { feed.watchers }
    func blockedCount(now: Date) -> Int { feed.blockedCount(now: now) }
}

/// The launch, with the environment passed in.
extension AppModel {
    func launchForTest(environment: [String: String]) { graph.launch(environment: environment) }
    func installBuiltInListsForTest(from directory: URL?) { graph.lifecycle.installBuiltInBlocklistsOnce(from: directory) }
    static func liveForTest(clock: any WallClock, activator: @escaping @MainActor () -> any SystemExtensionActivating) -> AppModel {
        AppModel(graph: .live(clock: clock, fileSystem: InMemoryFileSystem(), activatorFactory: { _ in activator() }))
    }
}
