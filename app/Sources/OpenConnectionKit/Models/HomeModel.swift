import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Something that waits for the person, in the order Home lists it. Broken protection is not one of them: it has the top of the page.
public enum HomeNeed: Identifiable, Equatable, Sendable {
    case questions(count: Int, app: String, place: String)
    case listFailed(name: String, reason: String)
    case rulesToReview(Int)
    /// Programs suggested them; they are off.
    case rulesSuggested(Int)

    public var id: String {
        switch self {
        case .questions: "questions"
        case .listFailed(let name, _): "list:" + name
        case .rulesToReview: "rules"
        case .rulesSuggested: "suggestions"
        }
    }
    public var title: String {
        switch self {
        case .questions(let count, let app, let place):
            count == 1 ? tr("%@ wants to connect to %@", app, place) : tr("%lld connections are waiting for your answer", count: count)
        case .listFailed(let name, _): tr("“%@” could not be updated", name)
        case .rulesToReview(let count): tr("%lld new rules to look over", count: count)
        case .rulesSuggested(let count): tr("%lld rules suggested by programs", count: count)
        }
    }
    public var detail: String {
        switch self {
        case .questions: tr("Nothing gets through until you answer.")
        case .listFailed(_, let reason): reason
        case .rulesToReview: tr("Already in force. Check that you agree.")
        case .rulesSuggested: tr("Nothing changes until you use them.")
        }
    }
    /// The words on its button, a key of the catalogue.
    var action: String {
        switch self {
        case .questions: "Answer Now"
        case .listFailed: "Show List"
        case .rulesToReview, .rulesSuggested: "Show Rules"
        }
    }
    var destination: MainDestination {
        switch self {
        case .questions: .alerts
        case .listFailed: .blocklists
        case .rulesToReview: .rules(.unapproved)
        case .rulesSuggested: .rules(.proposed)
        }
    }
    /// Whether something stands still or fails until the person acts.
    var isUrgent: Bool {
        switch self {
        case .questions, .listFailed: true
        case .rulesToReview, .rulesSuggested: false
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

    public init(
        controls: QuickControls, log: DestinationLog, repository: RuleRepository, monitor: MonitorScreenModel, alerts: AlertCoordinator,
        mirror: ConfigurationMirror
    ) {
        self.controls = controls
        self.log = log
        self.repository = repository
        self.monitor = monitor
        self.alerts = alerts
        self.mirror = mirror
    }

    /// Reads `unusual` again. Without a history there is nothing to compare with, so nothing is unusual.
    public func readUnusual() async {
        let reply = try? await monitor.feed.trafficSource?.newActivity(TrafficNewActivityQuery())
        guard !Task.isCancelled else { return }
        unusual = Array((reply?.programs ?? []).filter { $0.kind == .notable }.prefix(3))
    }

    public var needs: [HomeNeed] {
        var needs: [HomeNeed] = []
        if let first = alerts.queue.current {
            needs.append(.questions(count: alerts.queue.pending.count, app: AppName.of(first.processPath), place: first.displayHost))
        }
        for g in repository.blocklists where g.enabled {
            if let problem = mirror.subscription(forGroup: g.id)?.lastError { needs.append(.listFailed(name: repository.groupName(g.id), reason: problem)) }
        }
        let review = RuleQuery.count(in: repository, item: .unapproved)
        if review > 0 { needs.append(.rulesToReview(review)) }
        let suggested = repository.proposals.count
        if suggested > 0 { needs.append(.rulesSuggested(suggested)) }
        return needs
    }

    /// The sentence at the top. It names the one thing in force that matters most.
    public var headline: String {
        if controls.everythingBlocked { return tr("Every new connection is blocked") }
        switch controls.protection {
        case .off: return tr("Protection is off")
        case .starting: return tr("Starting up…")
        case .noService, .filterMissing: return tr("Your Mac is not protected")
        case .namesUnchecked: return tr("Your Mac is partly protected")
        case .protected: return tr("Your Mac is protected")
        }
    }
    public var explanation: String {
        if controls.everythingBlocked {
            return tr("Open connections were ended too. Click “Unblock Everything” to let apps connect again.")
        }
        return controls.protection == .protected ? controls.operationMode.promise : controls.protection.detail
    }

    /// How many apps talked to how many places since yesterday at this time, from the recorded list.
    public var lastDay: (apps: Int, places: Int) {
        let cutoff = repository.now.addingTimeInterval(-86_400)
        let recent = log.records.filter { $0.lastSeen >= cutoff }
        return (Set(recent.map(\.processPath)).count, Set(recent.map { $0.destination.lowercased() }).count)
    }
    /// "14 apps, 212 places, 37 blocked", the caption under the map.
    public var daySummary: String {
        let day = lastDay
        let parts = [tr("%lld apps", count: day.apps), tr("%lld places", count: day.places), tr("%lld blocked", count: monitor.feed.daily.denied)]
        return tr("Last 24 hours: %@", parts.joined(separator: " · "))
    }
    /// "Show All" under Blocked Lately: the map's list, with everything blocked in the last day. Returns where to go.
    public func showBlocked() -> MainDestination {
        monitor.filter = .denied
        monitor.range = .day
        monitor.search = ""
        return .activity
    }
    /// Blocked connections of the last day, one per app and place, newest first.
    public func blockedLately(limit: Int) -> [MonitorConnection] {
        let cutoff = repository.now.addingTimeInterval(-86_400)
        var seen = Set<String>()
        return Array(
            monitor.feed.connections.filter { $0.outcome == .denied && $0.lastSeen >= cutoff }.sorted { $0.lastSeen > $1.lastSeen }
                .filter { seen.insert($0.processPath + "\u{1f}" + $0.displayHost).inserted }.prefix(limit))
    }
}
