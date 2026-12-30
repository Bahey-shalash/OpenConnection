import Clocks
import Foundation
import Observation
import PolicyCore

/// Alerts that are not about a single connection (configuration problems, service errors, and similar).
public struct GeneralAlert: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var message: String
    public init(id: UUID = UUID(), title: String, message: String) {
        self.id = id
        self.title = title
        self.message = message
    }
}
/// Which alert the window shows next. Connection alerts always come first, then general alerts, then the new-network question.
public enum AlertKind: Equatable, Sendable { case connection, general, newNetwork }

/// What the alert jobs ask of the rest of the app. The composition root fills it in once; a job reads it when it runs.
@MainActor public final class AlertContext {
    public var source: (any PromptSource)?
    public var authoring: (any RuleAuthoring)?
    /// Makes a change that Edit > Undo takes back (`ChangeHistory.perform`), by the name it has there.
    var recording: (String, () throws -> Void) throws -> Void = { _, change in try change() }
    public var settings: () -> AppSettings.Alert = { AppSettings.Alert() }
    public var activeProfileID: () -> String? = { nil }
    /// The signed-in user. A rule for that user's own process is stored as theirs, not as a global rule.
    public var sessionUserID: () -> UInt32? = { nil }
    /// Whether a Forever rule made here starts out unapproved (Settings > Advanced).
    public var markNewRulesUnapproved: () -> Bool = { false }
    public var clock: any WallClock
    public var notifier: (any UserNotifying)?
    public var notificationsEnabled: (NotificationKind) -> Bool = { _ in true }
    /// True while this app is frontmost. Pending-alert notifications are only posted when it is not.
    public var appIsActive: () -> Bool = { false }
    /// Supplied by the network follower: whether an unknown network is waiting for a decision.
    public var newNetworkPending: () -> Bool = { false }
    /// Which of these connections would lead to a question under the rules in force now, by `Flow.id`.
    public var stillAsked: ([Flow]) -> Set<String> = { _ in [] }
    /// Whether other programs may let traffic through by pressing buttons (Settings > Security).
    var programsMayAnswer: () -> Bool = { false }
    /// Has VoiceOver say what is on screen already and so is not news to it.
    var announce: @MainActor (String) -> Void = SpokenNews.say
    public init(clock: any WallClock) { self.clock = clock }
}

/// The alerts waiting for an answer, which one is in front and what is chosen for it.
@MainActor @Observable public final class AlertQueue {
    public private(set) var pending: [AlertRequest] = []
    public private(set) var generalAlerts: [GeneralAlert] = []
    public var choice = AlertChoice()
    /// Alert shrunk to a corner badge. Cleared when a new alert arrives unless `keepMinimized` is on.
    public private(set) var isMinimized = false
    public var keepMinimized = false
    public private(set) var shownAt: Date?
    /// Whether "More About This Connection" and "More Options" are open. They stay so for the next question.
    public var detailsOpen = false
    public var moreScopes = false
    /// How long the duration the person picked stays the one the next question starts with.
    static let remembersPick: TimeInterval = 600
    @ObservationIgnored private var picked: (lifetime: LifetimeOption, at: Date)?
    private var lastCurrent: UUID?
    /// The answer to the question in front counts for longer than it did a moment ago.
    @ObservationIgnored private var offerChanged = false
    /// Questions that left here while the service may still name them: answered a moment ago, or dismissed.
    private var gone: Set<UUID> = []
    /// So many questions that came too late are kept.
    static let lateLimit = 20
    private let context: AlertContext

    public init(context: AlertContext) { self.context = context }
    public var current: AlertRequest? { pending.first }
    public var queuedBehind: Int { max(0, pending.count - 1) }
    public var currentGeneral: GeneralAlert? { generalAlerts.first }
    /// What the alert window should show now, by priority.
    public var nextKind: AlertKind? {
        if current != nil { return .connection }
        if currentGeneral != nil { return .general }
        if context.newNetworkPending() { return .newNetwork }
        return nil
    }

    /// Takes what the source says is pending: requests it no longer has go, new ones join at the back. Returns the new ones. A waiting
    /// request takes the news about its own connection (its process ended), but never becomes another connection under the person's eyes. When
    /// the attempt it shows closed and the service names another one of the same question, only the count of attempts is news.
    ///
    /// A question macOS gave up on stays, as long as the rules still ask. When the program tries again, or did so already, the new question takes
    /// its place.
    func merge(_ fetched: [AlertRequest]) -> [AlertRequest] {
        gone.formIntersection(fetched.map(\.id))
        let latest = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Set(pending.map(\.id))
        let open = openOnes(among: pending.filter { latest[$0.id] == nil })
        let added = fetched.filter { !known.contains($0.id) && !gone.contains($0.id) }
        let waiting = pending.compactMap { old in
            latest[old.id].map { new in
                if new.flowID == old.flowID { return new }
                var kept = old
                kept.attempts = new.attempts
                return kept
            }
        }
        let live = waiting + added
        var next: [AlertRequest] = []
        for old in pending {
            if latest[old.id] == nil, !open.contains(old.id) { continue }
            let place = live.first { $0.id == old.id } ?? live.first { $0.repeats(old) } ?? (old.isLate ? old : old.turnedLate())
            guard !next.contains(where: { $0.id == place.id }) else { continue }
            if lastCurrent == old.id { lastCurrent = place.id }
            next.append(place)
        }
        let fresh = added.filter { new in !next.contains { $0.id == new.id } }
        pending = next + fresh
        remove(lateOnesOverTheLimit())
        offerWhatHolds()
        return fresh
    }
    /// The late questions to drop, never the one in front: the oldest of the program that has the most, so that no program can push out the
    /// questions about another.
    private func lateOnesOverTheLimit() -> [UUID] {
        var kept = pending.filter(\.isLate)
        var over: [UUID] = []
        while kept.count > Self.lateLimit {
            let share = Dictionary(grouping: kept, by: \.processPath).mapValues(\.count)
            let behind = kept.filter { $0.id != current?.id }
            let most = behind.compactMap { share[$0.processPath] }.max()
            guard let next = behind.first(where: { share[$0.processPath] == most }) else { break }
            over.append(next.id)
            kept.removeAll { $0.id == next.id }
        }
        return over
    }
    /// The questions nobody waits for any more that are still worth an answer. A failed identity check is not: it is about that one connection.
    private func openOnes(among requests: [AlertRequest]) -> Set<UUID> {
        let flows = requests.filter { $0.signatureIssue == nil }.compactMap(\.flow)
        guard !flows.isEmpty else { return [] }
        let asked = context.stillAsked(flows)
        return Set(requests.filter { $0.flow.map { asked.contains($0.id) } == true }.map(\.id))
    }
    /// Drops the late questions that the rules answer by now.
    func dropSettled() {
        let late = pending.filter(\.isLate)
        remove(Set(late.map(\.id)).subtracting(openOnes(among: late)))
    }
    /// The service said that nobody waits for this question any more. False when it is not worth keeping.
    func turnLate(_ id: UUID) -> Bool {
        guard let i = pending.firstIndex(where: { $0.id == id }), openOnes(among: [pending[i]]).contains(id) else { return false }
        pending[i] = pending[i].turnedLate()
        offerWhatHolds()
        return true
    }
    /// A late answer cannot count for the one connection only.
    private func offerWhatHolds() {
        guard let current, current.id == lastCurrent, current.isLate, !AlertRuleBuilder.lifetimes(for: current).contains(choice.lifetime) else { return }
        choice.lifetime = AlertRuleBuilder.fallbackLifetime(for: current)
        offerChanged = true
    }
    /// Questions that waited for the end of a Focus, whose connections were refused then: those the rules still ask and nobody asks already.
    func addLate(_ requests: [AlertRequest]) -> [AlertRequest] {
        let open = openOnes(among: requests)
        let new = requests.filter { request in open.contains(request.id) && !pending.contains { $0.repeats(request) } }.map { $0.turnedLate() }
        pending += new
        remove(lateOnesOverTheLimit())
        return new.filter { late in pending.contains { $0.id == late.id } }
    }
    func add(_ request: AlertRequest) -> Bool {
        guard !pending.contains(where: { $0.id == request.id }) else { return false }
        pending.append(request)
        return true
    }
    func remove(_ ids: some Sequence<UUID>) {
        let drop = Set(ids)
        gone.formUnion(drop)
        pending.removeAll { drop.contains($0.id) }
    }
    func replace(_ id: UUID, with next: AlertRequest) -> Bool {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return false }
        pending[i] = next
        return true
    }
    func announce(_ r: AlertRequest) {
        guard !context.appIsActive(), context.notificationsEnabled(.connectionAlert) else { return }
        context.notifier?.post(kind: .connectionAlert, title: tr("An app wants to connect"), body: "\(r.processName) → \(r.displayHost)")
    }
    func post(_ alert: GeneralAlert) { generalAlerts.append(alert) }
    func dismissGeneral(_ id: UUID) { generalAlerts.removeAll { $0.id == id } }

    /// What changed in front of the queue.
    enum FrontChange {
        case unchanged, emptied
        /// The same question, but its answer counts for longer now: a click on its way was meant for less.
        case offerChanged
        case shown(AlertRequest)
    }
    /// After a change of the queue: when another alert is in front, gives it the default choice and restores it from the badge.
    func syncFront() -> FrontChange {
        defer { offerChanged = false }
        guard lastCurrent != current?.id else {
            guard offerChanged else { return .unchanged }
            shownAt = context.clock.now()
            return .offerChanged
        }
        lastCurrent = current?.id
        if !keepMinimized { isMinimized = false }
        guard let current else {
            shownAt = nil
            return .emptied
        }
        shownAt = context.clock.now()
        var next = AlertChoice(defaults: context.settings())
        let token = AlertRuleBuilder.defaultToken(for: current, choice: next)
        next.scope = token.scope
        next.portDetail = token.detail
        let offered = AlertRuleBuilder.lifetimes(for: current)
        if let picked, context.clock.now().timeIntervalSince(picked.at) < Self.remembersPick, offered.contains(picked.lifetime) {
            next.lifetime = picked.lifetime
        }
        if !offered.contains(next.lifetime) { next.lifetime = AlertRuleBuilder.fallbackLifetime(for: current) }
        choice = next
        return .shown(current)
    }
    /// Makes the next `syncFront` treat the alert in front as new, even with the same id. With an empty queue there is nothing to treat as
    /// new, so that `syncFront` reports no change and the countdown fields keep their last values until the next alert.
    func forgetFront() { lastCurrent = nil }

    /// The person picked how long the answer lasts.
    public func pick(_ lifetime: LifetimeOption) {
        choice.lifetime = lifetime
        picked = (lifetime, context.clock.now())
    }
    /// Moves a waiting question to the front, keeping the order of the others.
    func bringForward(_ id: UUID) {
        guard let i = pending.firstIndex(where: { $0.id == id }), i > 0 else { return }
        pending.insert(pending.remove(at: i), at: 0)
    }
    public func select(_ token: AlertToken) {
        choice.scope = token.scope
        choice.portDetail = token.detail
    }
    public var selectedTokenID: String { "\(choice.scope.rawValue)/\(choice.portDetail.rawValue)" }
    public func minimize() {
        guard current != nil else { return }
        isMinimized = true
    }
    public func restore() { isMinimized = false }
}
