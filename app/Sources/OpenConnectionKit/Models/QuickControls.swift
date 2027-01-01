import Clocks
import Foundation
import Observation
import PolicyCore

/// The switches of the menu bar and the Control Center.
@MainActor @Observable public final class QuickControls {
    public var notice: String?
    /// The last answer of the service to a change, when it refused.
    @ObservationIgnored private var refusal: String?
    private let store: RuleStore
    private let profiles: ProfileController
    private let clock: any WallClock
    /// The app or the service started less than `startTime` ago, so nothing is called broken yet.
    private var isStarting = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// How long the service and the filter may take to find each other.
    static let startTime: TimeInterval = 45
    /// What protected this Mac when the service went away a moment ago. macOS starts it again within a second and the filter lets nothing new
    /// through undecided for as long as this, so until then nothing is broken.
    private var beforeLoss: ProtectionState?
    @ObservationIgnored private var returning: Task<Void, Never>?
    static let returnTime: TimeInterval = 3

    init(store: RuleStore, profiles: ProfileController, clock: any WallClock) {
        self.clock = clock
        self.store = store
        self.profiles = profiles
    }
    public var filterEnabled: Bool {
        get { store.settings.general.filterEnabled }
        set { setFilter(on: newValue, resumesAt: nil) }
    }
    /// When the service turns protection on again, or nil while it is on and when it stays off until the person switches it on.
    public var resumesAt: Date? { filterEnabled ? nil : store.settings.general.filterResumesAt }
    /// Switches protection off for a while, or until the person switches it on.
    public func pause(_ pause: ProtectionPause?) { setFilter(on: false, resumesAt: pause?.end(from: clock.now())) }
    private func setFilter(on: Bool, resumesAt: Date?) {
        var general = store.settings.general
        general.filterEnabled = on
        general.filterResumesAt = resumesAt
        // Off means off: the service would keep everything blocked, and this Mac offline with its protection switched off.
        if !on { general.blockAllTraffic = false }
        store.settings.general = general
    }
    /// What the switch achieves. Read from the service, never from the switch alone.
    public var protection: ProtectionState { state(filterEnabled: filterEnabled) }
    /// The state with the switch in this position. "Block Everything" holds in both: the service looks at it first.
    private func state(filterEnabled: Bool) -> ProtectionState {
        let dns = store.settings.dns
        let listsNeedNames = dns.dnsBlocking && store.repository.blocklists.contains { $0.enabled }
        let now = ProtectionState(
            filterEnabled: filterEnabled, connected: store.mirror.isRemote && !store.mirror.serviceAway, status: store.mirror.status.filterVerification,
            needsDNSProxy: dns.enabled || listsNeedNames || (store.mirror.status.filterVerification?.dnsProxyConnected != true && allowsByName),
            isSetUp: isSetUp(), isStarting: isStarting)
        guard let beforeLoss, now != .off, now != .notSetUp, now != .protected else { return now }
        return beforeLoss
    }
    /// A site allowed by its name is only recognised from the lookup the DNS proxy saw: a program's own word for the name allows nothing.
    private var allowsByName: Bool {
        store.repository.rules.individual.contains {
            $0.action == .allow && $0.enabled != false && $0.presentation == nil && ($0.destination?.kind == .host || $0.destination?.kind == .domain)
        }
    }
    /// The service went away a moment ago and is expected back at once.
    var isReturning: Bool { beforeLoss != nil }
    /// The filter keeps everything blocked although the service is away: Block Everything or Block mode was in force when it left, or whatever
    /// nobody can decide is to be blocked. The switches here cannot change that, because the service carries them out.
    public var isHeldClosed: Bool {
        let blocksWithoutService = operationMode == .silentDeny || store.settings.general.filterFailMode == .denyAll
        return state(filterEnabled: true) == .noService && filterRuns() && (blockAllTraffic || filterEnabled && blocksWithoutService)
    }
    /// The switches do something now. The service carries them out, so while it is away they would only say what is not so.
    public var canSwitch: Bool { !store.mirror.serviceAway && !isHeldClosed && !isReading }
    /// The app has just started and the service has not said yet what is set. What this app has in its own file can be something else.
    private var isReading: Bool { isStarting && !store.mirror.isRemote && expectsService() }
    /// What happens to a new app, or nil while that is not known.
    var knownMode: OperationMode? { isReading ? nil : operationMode }
    /// There is a background service to ask. Set by the graph.
    @ObservationIgnored var expectsService: () -> Bool = { false }
    /// The parts are on this Mac, or were not looked for yet. Set by the graph.
    @ObservationIgnored var isSetUp: () -> Bool = { true }
    /// What is wrong with the protection, or what it does.
    public var protectionDetail: String {
        if isHeldClosed { return tr("The background service is not answering. Until it is back, new connections stay blocked, as you had chosen.") }
        let now = protection
        return [now.detail, now == .namesUnchecked ? whyProxyIsOff() : nil].compactMap(\.self).joined(separator: " ")
    }
    /// Why the DNS proxy is off, where that is known: another app's can have taken its place. Set by the graph.
    @ObservationIgnored var whyProxyIsOff: () -> String? = { nil }
    /// macOS lists the filter as switched on. Set by the graph.
    @ObservationIgnored var filterRuns: () -> Bool = { false }
    /// Switches the filter off at macOS. Set by the graph.
    @ObservationIgnored var switchFilterOff: () async -> Void = {}
    /// The way back online when the service does not answer. The filter is switched on again under System.
    public func letEverythingThrough() async {
        notice = nil
        await switchFilterOff()
    }
    /// The app or the service has just started.
    func beginStart() {
        isStarting = true
        starting?.cancel()
        starting = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.startTime)) != nil else { return }
            self?.isStarting = false
        }
    }
    /// The service was there and went away: that is no start, and has to be said as soon as it is not back at once.
    func serviceLeft() {
        starting?.cancel()
        isStarting = false
        // Later tries to reach a service that stays away are no new loss.
        guard !store.mirror.serviceAway, protection.isFiltering else { return }
        beforeLoss = protection
        returning?.cancel()
        returning = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.returnTime)) != nil else { return }
            self?.beforeLoss = nil
        }
    }
    /// The internet kill switch (LuLu's block mode). The service denies every new connection while it is on.
    public var blockAllTraffic: Bool {
        get { store.settings.general.blockAllTraffic }
        set {
            var general = store.settings.general
            general.blockAllTraffic = newValue
            if newValue { (general.filterEnabled, general.filterResumesAt) = (true, nil) }
            store.settings.general = general
        }
    }
    /// "Block Everything" is on and something enforces it. With the filter missing nothing is blocked, whatever the switch says.
    public var everythingBlocked: Bool { blockAllTraffic && state(filterEnabled: true).isFiltering }
    /// Nothing new gets through: "Block Everything" is enforced, or the filter keeps it so without the service. Every mark of the state shows it.
    var showsBlocked: Bool { everythingBlocked || isHeldClosed }
    /// What the lists name is blocked now. Not with protection off or its parts away, when nothing is; a start takes only a moment.
    var listsApply: Bool { protection.isFiltering || protection == .starting || showsBlocked }
    public var operationMode: OperationMode {
        get { store.mode }
        set {
            do {
                try profiles.setModeInForce(newValue)
                notice = nil
            } catch { notice = errorText(error) }
        }
    }
    /// The mode of a profile is part of it, and profiles are locked together with the rules (Settings > Security).
    public var canChooseMode: Bool { profiles.active == nil || !store.editingLocked }
    /// New apps are decided without a question from now on, and the questions that wait are closed. A reason when the mode cannot be changed: then
    /// apps go on asking, and the questions stay.
    func stopAsking(_ mode: OperationMode, closing alerts: AlertCoordinator) -> String? {
        do { try profiles.setModeInForce(mode) } catch { return errorText(error) }
        alerts.stopAsking()
        return nil
    }
    /// The service took a change, or refused it. A refusal stays in the panel until the next change goes through.
    func serviceAnswered(_ problem: String?) {
        if let problem { notice = problem } else if notice == refusal { notice = nil }
        refusal = problem
    }
    public var activeProfileName: String { profiles.active?.name ?? tr("No Profile") }
    public func activateProfile(_ id: String?) {
        do {
            try profiles.activate(id)
            notice = nil
        } catch { notice = errorText(error) }
    }
}
