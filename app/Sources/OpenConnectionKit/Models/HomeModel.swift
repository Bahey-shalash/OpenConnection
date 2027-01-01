import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Something that waits for the person, in the order Home lists it. Broken protection is not one of them: it has the top of the page.
public enum HomeNeed: Identifiable, Equatable, Sendable {
    case questions(count: Int, app: String, place: String, isIncoming: Bool = false)
    case listFailed(name: String, reason: String)
    /// Lists that block nothing, because the service found them damaged or left them out after it had crashed several times.
    case listsOff(count: Int, notice: String)
    /// The rules or settings are the version before the last change.
    case changeMissing
    /// The service records nothing: its files are damaged, or they are an older copy that someone has to accept.
    case historyStopped(olderCopy: Bool)
    /// Nobody has said yet what to do on the network this Mac is in.
    case newNetwork(name: String)
    case rulesToReview(Int)
    /// Programs suggested them; they are off.
    case rulesSuggested(Int)

    public var id: String {
        switch self {
        case .questions: "questions"
        case .listFailed(let name, _): "list:" + name
        case .listsOff: "lists"
        case .changeMissing: "change"
        case .historyStopped: "history"
        case .newNetwork: "network"
        case .rulesToReview: "rules"
        case .rulesSuggested: "suggestions"
        }
    }
    public var title: String {
        switch self {
        case .questions(1, let app, let place, let isIncoming):
            isIncoming ? tr("%@ wants to accept an incoming connection from %@", app, place) : tr("%@ wants to connect to %@", app, place)
        case .questions(let count, _, _, _): tr("%lld connections are waiting for your answer", count: count)
        case .listFailed(let name, _): tr("“%@” could not be updated", name)
        case .listsOff(let count, _): tr("%lld blocklists are off", count: count)
        case .changeMissing: tr("Your last change may be missing")
        case .historyStopped: tr("Your history is not being recorded")
        case .newNetwork: tr("You joined a new network")
        case .rulesToReview(let count): tr("%lld new rules to look over", count: count)
        case .rulesSuggested(let count): tr("%lld rules suggested by programs", count: count)
        }
    }
    public var detail: String {
        switch self {
        case .questions: tr("Nothing gets through until you answer.")
        case .listFailed(_, let reason): reason
        case .listsOff(_, let notice): notice
        case .changeMissing: tr("An earlier version is in force. Check your latest rules and settings.")
        case .historyStopped: tr("The numbers in this app stand still. Your rules keep working.")
        case .newNetwork(let name): tr("%@: choose what happens whenever this Mac joins it.", name)
        case .rulesToReview: tr("Already in force. Check that you agree.")
        case .rulesSuggested: tr("Nothing changes until you use them.")
        }
    }
    /// The words on its button, a key of the catalogue.
    var action: String {
        switch self {
        case .questions: "Answer Now"
        case .listFailed: "Show List"
        case .listsOff: "Show Lists"
        case .historyStopped, .newNetwork: "Open Settings…"
        case .changeMissing, .rulesToReview, .rulesSuggested: "Show Rules"
        }
    }
    /// The page it is about, or nil for one that Settings has.
    var destination: MainDestination? {
        switch self {
        case .questions: .alerts
        case .listFailed, .listsOff: .blocklists
        case .changeMissing: .rules(.all)
        case .historyStopped, .newNetwork: nil
        case .rulesToReview: .rules(.unapproved)
        case .rulesSuggested: .rules(.proposed)
        }
    }
    /// Where Settings has the way out: starting afresh, accepting the older copy, or the question about the network.
    var pane: SettingsPane? {
        switch self {
        case .historyStopped(let olderCopy): olderCopy ? .advanced : .monitor
        case .newNetwork: .profiles
        case .questions, .listFailed, .listsOff, .changeMissing, .rulesToReview, .rulesSuggested: nil
        }
    }
    /// Whether something stands still or fails until the person acts.
    var isUrgent: Bool {
        switch self {
        case .questions, .listFailed, .listsOff, .changeMissing, .historyStopped: true
        case .newNetwork, .rulesToReview, .rulesSuggested: false
        }
    }
}

/// What Home says: one sentence about protection, what needs an answer, and the day in numbers.
@MainActor @Observable public final class HomeModel {
    /// Apps that seldom talk to a new place and did today, from the service's history.
    public private(set) var unusual: [ProgramActivityRow] = []
    private let controls: QuickControls
    private let log: DestinationLog
    private let repository: RuleRepository
    private let monitor: MonitorScreenModel
    private let alerts: AlertCoordinator
    private let mirror: ConfigurationMirror
    private let network: NetworkFollower

    public init(
        controls: QuickControls, log: DestinationLog, repository: RuleRepository, monitor: MonitorScreenModel, alerts: AlertCoordinator,
        mirror: ConfigurationMirror, network: NetworkFollower
    ) {
        self.controls = controls
        self.log = log
        self.repository = repository
        self.monitor = monitor
        self.alerts = alerts
        self.mirror = mirror
        self.network = network
    }

    /// Reads `unusual` again. Without a history there is nothing to compare with, so nothing is unusual.
    public func readUnusual() async {
        let reply = try? await monitor.feed.trafficSource?.newActivity(TrafficNewActivityQuery())
        guard !Task.isCancelled else { return }
        unusual = Array((reply?.programs ?? []).filter { $0.kind == .notable }.prefix(3))
    }

    // Home asks for each of these several times while it is laid out, and they go through every rule, place or connection.
    @ObservationIgnored private let keptNeeds = Kept<Bool, [HomeNeed]>()
    @ObservationIgnored private let keptDay = Kept<Bool, (apps: [Date], places: [Date])>()
    /// How often each was worked out. For tests.
    var timesWorkedOut: (needs: Int, day: Int) { (keptNeeds.timesWorkedOut, keptDay.timesWorkedOut) }

    public var needs: [HomeNeed] { keptNeeds.value { workedOutNeeds() } }
    private func workedOutNeeds() -> [HomeNeed] {
        var needs: [HomeNeed] = []
        if let first = alerts.queue.current {
            needs.append(
                .questions(
                    count: alerts.queue.pending.count, app: first.whoAsks, place: first.displayHost,
                    isIncoming: first.direction == .incoming))
        }
        let status = mirror.status
        if status.missesAChange, !status.sawMissingChange { needs.append(.changeMissing) }
        let off = repository.blocklists.filter { $0.enabled && status.listsOff.contains($0.id) }.count
        if off > 0, let notice = status.listNotice(groupName: repository.groupName) { needs.append(.listsOff(count: off, notice: notice)) }
        for g in repository.blocklists where g.enabled {
            if let problem = mirror.subscription(forGroup: g.id)?.lastError { needs.append(.listFailed(name: repository.groupName(g.id), reason: problem)) }
        }
        if monitor.feed.statisticsProblem != nil {
            needs.append(.historyStopped(olderCopy: mirror.status.trafficStatus?.state == .rollbackDetected))
        }
        if let question = network.question { needs.append(.newNetwork(name: SettingsText.networkTitle(question))) }
        let review = RuleQuery.count(in: repository, item: .unapproved)
        if review > 0 { needs.append(.rulesToReview(review)) }
        let suggested = repository.proposals.count
        if suggested > 0 { needs.append(.rulesSuggested(suggested)) }
        return needs
    }

    /// The sentence at the top. It names the one thing in force that matters most.
    public var headline: String {
        if controls.showsBlocked { return tr("Every new connection is blocked") }
        switch controls.protection {
        case .off: return tr("Protection is off")
        case .starting: return tr("Starting up…")
        case .notSetUp, .noService, .filterMissing: return tr("Your Mac is not protected")
        case .namesUnchecked: return tr("Your Mac is partly protected")
        case .protected: return tr("Your Mac is protected")
        }
    }
    public var explanation: String {
        if controls.everythingBlocked {
            return tr("Open connections were ended too. Click “Unblock Everything” to let apps connect again.")
        }
        if controls.isHeldClosed { return controls.protectionDetail }
        if let end = controls.resumesAt { return tr("It turns itself on again at %@.", end.formatted(date: .omitted, time: .shortened)) }
        return controls.protection == .protected ? controls.operationMode.promise : controls.protectionDetail
    }

    /// How many apps talked to how many sites since yesterday at this time, from the recorded list.
    public var lastDay: (apps: Int, places: Int) {
        // The clock moves every few seconds: it only looks up a place in times that are kept until the list changes.
        let seen = keptDay.value { (Self.latest(log.records, of: \.processPath), Self.latest(log.records) { $0.destination.lowercased() }) }
        let cutoff = monitor.feed.moment.addingTimeInterval(-86_400)
        return (Self.count(seen.apps, from: cutoff), Self.count(seen.places, from: cutoff))
    }
    /// When each name was seen last, the earliest first.
    private static func latest(_ records: [DestinationRecord], of name: (DestinationRecord) -> String) -> [Date] {
        Dictionary(records.map { (name($0), $0.lastSeen) }, uniquingKeysWith: max).values.sorted()
    }
    /// How many of these sorted times are `cutoff` or later.
    private static func count(_ times: [Date], from cutoff: Date) -> Int {
        var low = 0
        var high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] < cutoff { low = middle + 1 } else { high = middle }
        }
        return times.count - low
    }
    /// "14 apps, 212 sites, 37 blocked", the caption under the map. What was blocked comes from the service, and is not a number before it answers;
    /// nor are apps and sites while their list is on its way, or the caption would say for a moment that there were none.
    public var daySummary: String {
        var parts: [String] = []
        if !log.isOnItsWay {
            let day = lastDay
            parts = [tr("%lld apps", count: day.apps), tr("%lld sites", count: day.places)]
        }
        if monitor.feed.hasData { parts.append(tr("%lld blocked", count: monitor.feed.daily.denied)) }
        return parts.isEmpty ? "" : tr("Last 24 hours: %@", parts.joined(separator: " · "))
    }
    /// "Show All" under Blocked Lately: the map's list, with everything blocked in the last day. A link narrows it so.
    public func narrowToBlocked() {
        monitor.filter = .denied
        monitor.range = .day
        monitor.search = ""
        monitor.includeLocalNetwork = true
        monitor.onlyPrivateRelay = false
        monitor.geo.clearSelection()
        monitor.page.list.selection = nil
    }
    /// When something was blocked last that no list stopped. What a list stops was meant to be stopped, and happens all day: a menu bar item
    /// that shows each would be red for good. Nor one from later than now: the clock was set back, and it would hide every new one until then.
    func lastUnexpectedDenial(now: Date) -> Date? {
        monitor.recentlyDenied(now: now).first { $0.lastSeen < now.addingTimeInterval(5) && !repository.isOnBlocklist($0) }?.lastSeen
    }
    /// Blocked connections of the last day, one per app and place, newest first.
    public func blockedLately(limit: Int) -> [MonitorConnection] {
        let cutoff = monitor.feed.moment.addingTimeInterval(-86_400)
        return Array(monitor.feed.denials.filter { $0.lastSeen >= cutoff }.prefix(limit))
    }
}
