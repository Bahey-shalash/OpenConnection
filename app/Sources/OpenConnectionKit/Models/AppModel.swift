import Clocks
import Foundation
import Observation
import PolicyCore

/// What views still take: a thin holder of the graph's parts, with forwarding where views read one part through another's name. Nothing
/// lives here. It goes when the views take their own models.
@MainActor @Observable public final class AppModel {
    public let graph: AppGraph

    public init(graph: AppGraph) { self.graph = graph }

    // MARK: the graph's parts
    public var clock: any WallClock { graph.clock }
    public var store: RuleStore { graph.store }
    public var alerts: AlertCoordinator { graph.alerts }
    public var monitor: MonitorScreenModel { graph.monitor }
    public var profiles: ProfileController { graph.profiles }
    public var activation: ActivationModel { graph.activation }
    public var simulation: Simulation { graph.simulation }
    public var service: ServiceConnection { graph.service }
    public var verdicts: TemporaryVerdicts { graph.verdicts }
    public var updates: UpdateModel { graph.updates }
    public var backup: BackupController { graph.backup }
    public var dns: DNSDashboardModel { graph.dns }
    public var destinations: DestinationLog { graph.destinations }
    public var fetcher: any SubscriptionFetching { graph.fetcher }
    public var hotKeys: HotKeyCoordinator { graph.hotKeys }

    // MARK: navigation
    public var ruleSearchRequest: String? {
        get { graph.navigator.ruleSearchRequest }
        set { graph.navigator.ruleSearchRequest = newValue }
    }
    public var navigation: NavigationRequest? {
        get { graph.navigator.navigation }
        set { graph.navigator.navigation = newValue }
    }
    public var settingsPane: SettingsPane {
        get { graph.navigator.settingsPane }
        set { graph.navigator.settingsPane = newValue }
    }
    public var windowOpener: ((String) -> Void)? {
        get { graph.navigator.windowOpener }
        set { graph.navigator.windowOpener = newValue }
    }
    public var settingsOpener: (() -> Void)? {
        get { graph.navigator.settingsOpener }
        set { graph.navigator.settingsOpener = newValue }
    }
    public var pendingSubscriptionURL: URL? {
        get { graph.navigator.pendingSubscriptionURL }
        set { graph.navigator.pendingSubscriptionURL = newValue }
    }
    @discardableResult public func handle(_ url: URL) -> DeepLinkAction? { graph.navigator.handle(url) }

    // MARK: quick controls
    public var filterEnabled: Bool {
        get { graph.controls.filterEnabled }
        set { graph.controls.filterEnabled = newValue }
    }
    public var blockAllTraffic: Bool {
        get { graph.controls.blockAllTraffic }
        set { graph.controls.blockAllTraffic = newValue }
    }
    public var operationMode: OperationMode {
        get { graph.controls.operationMode }
        set { graph.controls.operationMode = newValue }
    }
    public var activeProfileName: String { graph.controls.activeProfileName }
    public func activateProfile(_ id: String?) { graph.controls.activateProfile(id) }
    public var notice: String? {
        get { graph.controls.notice }
        set { graph.controls.notice = newValue }
    }

    // MARK: settings actions
    public var dnsTestResult: DNSTestResult? { graph.dnsTest.result }
    public var canRunDNSTest: Bool { graph.dnsTest.canRun }
    public func runDNSTest() async { await graph.dnsTest.run() }
    public var canDownloadListsLocally: Bool { graph.canDownloadListsLocally }
    public func checkForUpdates() async { await graph.updates.check(force: true) }

    // MARK: lifecycle
    public func attachWindows(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        graph.lifecycle.attachWindows(open: open, dismiss: dismiss)
    }
    public func applyHotKeys() { graph.lifecycle.applyHotKeys() }
}
