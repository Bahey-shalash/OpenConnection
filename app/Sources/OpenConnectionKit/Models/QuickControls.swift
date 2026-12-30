import Clocks
import Foundation
import Observation
import PolicyCore

/// The switches of the menu bar and the Control Center. Each change also re-evaluates the simulation's flows.
@MainActor @Observable public final class QuickControls {
    public var notice: String?
    private let store: RuleStore
    private let simulation: Simulation
    private let profiles: ProfileController
    private let clock: any WallClock
    /// The app or the service started less than `startTime` ago, so nothing is called broken yet.
    private var isStarting = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// How long the service and the filter may take to find each other.
    static let startTime: TimeInterval = 45

    init(store: RuleStore, simulation: Simulation, profiles: ProfileController, clock: any WallClock) {
        self.clock = clock
        self.store = store
        self.simulation = simulation
        self.profiles = profiles
    }
    public var filterEnabled: Bool {
        get { store.settings.general.filterEnabled }
        set {
            store.settings.general.filterEnabled = newValue
            simulation.refresh()
        }
    }
    /// What the switch achieves. Read from the service, never from the switch alone.
    public var protection: ProtectionState {
        let dns = store.settings.dns
        let listsNeedNames = dns.dnsBlocking && store.repository.blocklists.contains { $0.enabled }
        return ProtectionState(
            filterEnabled: filterEnabled, connected: store.mirror.isRemote && !store.mirror.serviceAway, status: store.mirror.status.filterVerification,
            needsDNSProxy: dns.enabled || listsNeedNames, isStarting: isStarting)
    }
    /// The filter keeps everything blocked although the service is away: Block Everything or Block mode was in force when it left. The switches
    /// here cannot change that, because the service carries them out.
    public var isHeldClosed: Bool {
        protection == .noService && filterRuns() && (blockAllTraffic || filterEnabled && operationMode == .silentDeny)
    }
    /// What is wrong with the protection, or what it does.
    public var protectionDetail: String {
        isHeldClosed ? tr("The background service is not answering. Until it is back, new connections stay blocked, as you had chosen.") : protection.detail
    }
    /// macOS lists the filter as switched on. Set by the graph.
    @ObservationIgnored var filterRuns: () -> Bool = { false }
    /// Switches the filter off at macOS. Set by the graph.
    @ObservationIgnored var switchFilterOff: () async -> Void = {}
    /// The way back online when the service does not answer. The filter is switched on again under System.
    public func letEverythingThrough() async { await switchFilterOff() }
    /// The app or the service has just started.
    func beginStart() {
        isStarting = true
        starting?.cancel()
        starting = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.startTime)) != nil else { return }
            self?.isStarting = false
        }
    }
    /// The service was there and went away: that is no start, and has to be said at once.
    func endStart() {
        starting?.cancel()
        isStarting = false
    }
    /// The internet kill switch (LuLu's block mode). The service denies every new connection while it is on.
    public var blockAllTraffic: Bool {
        get { store.settings.general.blockAllTraffic }
        set {
            store.settings.general.blockAllTraffic = newValue
            simulation.refresh()
        }
    }
    /// "Block Everything" is on and something enforces it. With the filter off or missing nothing is blocked, whatever the switch says.
    public var everythingBlocked: Bool { blockAllTraffic && protection.isFiltering }
    public var operationMode: OperationMode {
        get { store.mode }
        set {
            store.mode = newValue
            simulation.refresh()
        }
    }
    public var activeProfileName: String { profiles.active?.name ?? tr("No Profile") }
    public func activateProfile(_ id: String?) {
        do {
            try profiles.activate(id)
            simulation.refresh()
            notice = nil
        } catch { notice = errorText(error) }
    }
}
