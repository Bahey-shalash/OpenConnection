import Foundation
import Observation
import PolicyCore

/// The switches of the menu bar and the Control Center. Each change also re-evaluates the simulation's flows.
@MainActor @Observable public final class QuickControls {
    public var notice: String?
    private let store: RuleStore
    private let simulation: Simulation
    private let profiles: ProfileController

    public init(store: RuleStore, simulation: Simulation, profiles: ProfileController) {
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
            needsDNSProxy: dns.enabled || listsNeedNames)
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
        } catch { notice = String(describing: error) }
    }
}
