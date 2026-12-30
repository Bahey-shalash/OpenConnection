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
    /// Supplied by the profile controller: whether an unknown network is waiting for a decision.
    public var newNetworkPending: () -> Bool = { false }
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
    func merge(_ fetched: [AlertRequest]) -> [AlertRequest] {
        let known = Set(pending.map(\.id))
        let latest = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let added = fetched.filter { !known.contains($0.id) }
        pending =
            pending.compactMap { old in
                guard let new = latest[old.id] else { return nil }
                if new.flowID == old.flowID { return new }
                var kept = old
                kept.attempts = new.attempts
                return kept
            } + added
        return added
    }
    func add(_ request: AlertRequest) -> Bool {
        guard !pending.contains(where: { $0.id == request.id }) else { return false }
        pending.append(request)
        return true
    }
    func remove(_ ids: some Sequence<UUID>) {
        let drop = Set(ids)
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
        case shown(AlertRequest)
    }
    /// After a change of the queue: when another alert is in front, gives it the default choice and restores it from the badge.
    func syncFront() -> FrontChange {
        guard lastCurrent != current?.id else { return .unchanged }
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
        if !offered.contains(next.lifetime) { next.lifetime = .once }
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
    /// The arrow keys: the row above or below the selected one, stopping at the ends.
    public func moveSelection(by step: Int, among tokens: [AlertToken]) {
        guard !tokens.isEmpty else { return }
        let at = tokens.firstIndex { $0.id == selectedTokenID } ?? 0
        select(tokens[min(max(at + step, 0), tokens.count - 1)])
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
