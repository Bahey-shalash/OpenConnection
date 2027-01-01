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
    /// Which of these connections would lead to a question under the rules in force now and these answers, by `Flow.id`.
    public var stillAsked: ([Flow], [Rule]) -> Set<String> = { _, _ in [] }
    /// Which of these connections this rule decides, by `Flow.id`.
    public var settled: ([Flow], Rule) -> Set<String> = { _, _ in [] }
    /// Whether other programs may let traffic through by pressing buttons (Settings > Security).
    var programsMayAnswer: () -> Bool = { false }
    /// Has VoiceOver say what is on screen already and so is not news to it.
    var announce: @MainActor (String) -> Void = SpokenNews.say
    public init(clock: any WallClock) { self.clock = clock }
    /// Rule editing is turned off (Settings > Security): an answer counts once. The service does not read that setting, so the app holds the rule back.
    var editingLocked: Bool { (authoring as? RuleRepository)?.settings.security.allowRuleEditing == false }
}

/// The alerts waiting for an answer, which one is in front and what is chosen for it.
@MainActor @Observable public final class AlertQueue {
    public private(set) var pending: [AlertRequest] = []
    public private(set) var generalAlerts: [GeneralAlert] = []
    public var choice = AlertChoice()
    /// Alert shrunk to a corner badge. Cleared when a new alert arrives unless `keepMinimized` is on.
    public private(set) var isMinimized = false
    public var keepMinimized = false
    /// By the clock that only runs forward (`uptime`): how long the question has stood must not change when the time of day is set.
    public private(set) var shownAt: TimeInterval?
    /// Whether "More About This Connection" and "More Options" are open. They stay so for the next question.
    public var detailsOpen = false
    public var moreScopes = false
    /// How long the duration the person picked for an app stays the one its next question starts with. "Forever" is chosen each time anew.
    static let remembersPick: TimeInterval = 600
    @ObservationIgnored private var picked: (lifetime: LifetimeOption, app: String, at: Date)?
    private var lastCurrent: UUID?
    /// The answer to the question in front lasts for another time than it did a moment ago.
    @ObservationIgnored private var offerChanged = false
    /// Questions that left here while the service may still name them: answered a moment ago, or dismissed.
    private var gone: Set<UUID> = []
    /// The answers saved as rules lately, which the app's own rules may not hold yet, and the questions they settled. In uptime.
    @ObservationIgnored private var answers: [(rule: Rule, at: TimeInterval)] = []
    private var settled: [UUID: TimeInterval] = [:]
    /// The question whose answer is on its way. The service drops it before its reply is here, which is not the end of its connection.
    var answering: UUID? { didSet { if answering != nil { leftWhileAnswering = false } } }
    private(set) var leftWhileAnswering = false
    /// How long the app's rules take at most to catch up with an answer. A question the service still asks after that comes back.
    static let catchUp: TimeInterval = 5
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
        settled = settled.filter { gone, at in !hasCaughtUp(since: at) && fetched.contains { $0.id == gone } }
        let latest = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = Set(pending.map(\.id))
        let open = openOnes(among: pending.filter { latest[$0.id] == nil })
        let added = fetched.filter { !known.contains($0.id) && !gone.contains($0.id) && settled[$0.id] == nil }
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
            if latest[old.id] == nil, old.id == answering {
                leftWhileAnswering = true
                next.append(old)
                continue
            }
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
        let asked = context.stillAsked(flows, answers.filter { !hasCaughtUp(since: $0.at) }.map(\.rule))
        return Set(requests.filter { $0.flow.map { asked.contains($0.id) } == true }.map(\.id))
    }
    /// The service fills in which run of the program, login or boot "Until quit" and the like mean. Without that a rule counts for nothing.
    private static func asSaved(_ rule: Rule, to request: AlertRequest) -> Rule? {
        guard let binding = rule.lifetime?.kind.tokenBinding, rule.lifetime?.token == nil else { return rule }
        let token =
            switch binding {
            case .processInstance: request.processInstanceID
            case .loginSession: request.loginSessionID
            case .boot: request.bootID
            }
        guard let token else { return nil }
        var rule = rule
        rule.lifetime?.token = token
        return rule
    }
    private func hasCaughtUp(since time: TimeInterval) -> Bool { context.clock.uptime() - time >= Self.catchUp }
    /// An answer became a rule. Programs often open several connections at once: the others it decides go too. The service lets them through or
    /// refuses them at that moment, and what is left of them must not look as if the answer had come too late.
    func answerSaved(_ rule: Rule, to answered: AlertRequest) {
        guard let rule = Self.asSaved(rule, to: answered) else { return }
        let now = context.clock.uptime()
        answers.removeAll { hasCaughtUp(since: $0.at) }
        answers.append((rule, now))
        let open = pending.filter { !$0.isLate && $0.signatureIssue == nil }
        let decided = context.settled(open.compactMap(\.flow), rule)
        for request in open where request.flow.map({ decided.contains($0.id) }) == true { settled[request.id] = now }
        pending.removeAll { settled[$0.id] != nil }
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
    /// How long an answer to `request` can last, as the menu has it.
    func lifetimes(for request: AlertRequest) -> [[LifetimeOption]] { AlertRuleBuilder.lifetimeGroups(for: request, editingLocked: context.editingLocked) }
    func offers(_ lifetime: LifetimeOption, for request: AlertRequest) -> Bool {
        AlertRuleBuilder.lifetimes(for: request, editingLocked: context.editingLocked).contains(lifetime)
    }
    /// A late answer cannot count for the one connection only, and no rule ends with an app that has quit.
    private func offerWhatHolds() {
        guard let current, current.id == lastCurrent, !offers(choice.lifetime, for: current) else { return }
        choice.lifetime = AlertRuleBuilder.fallbackLifetime(for: current)
        offerChanged = true
    }
    /// Questions that waited for the end of a Focus, whose connections were refused then: those the rules still ask and nobody asks already.
    func addLate(_ requests: [AlertRequest]) -> [AlertRequest] {
        let open = openOnes(among: requests)
        var new: [AlertRequest] = []
        for request in requests where open.contains(request.id) && !(pending + new).contains(where: { $0.repeats(request) }) {
            new.append(request.turnedLate(waitedForFocus: true))
        }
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
    /// Lets questions that were closed without an answer come back, while the service still asks them.
    func reopen(_ ids: some Sequence<UUID>) { gone.subtract(ids) }
    func replace(_ id: UUID, with next: AlertRequest) -> Bool {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return false }
        pending[i] = next
        return true
    }
    func announce(_ r: AlertRequest) {
        guard !context.appIsActive(), context.notificationsEnabled(.connectionAlert) else { return }
        context.notifier?.post(
            kind: .connectionAlert, title: r.direction == .incoming ? tr("An app wants to accept a connection") : tr("An app wants to connect"),
            body: r.route,
            target: .question(r.id, app: r.processPath))
    }
    func post(_ alert: GeneralAlert) { generalAlerts.append(alert) }
    func dismissGeneral(_ id: UUID) { generalAlerts.removeAll { $0.id == id } }

    /// What changed in front of the queue.
    enum FrontChange {
        case unchanged, emptied
        /// The same question, but its answer lasts for another time now, and a click on its way was not meant for that.
        case offerChanged
        case shown(AlertRequest)
    }
    /// After a change of the queue: when another alert is in front, gives it the default choice and restores it from the badge.
    func syncFront() -> FrontChange {
        defer { offerChanged = false }
        guard lastCurrent != current?.id else {
            guard offerChanged else { return .unchanged }
            shownAt = context.clock.uptime()
            return .offerChanged
        }
        lastCurrent = current?.id
        if !keepMinimized { isMinimized = false }
        guard let current else {
            shownAt = nil
            return .emptied
        }
        shownAt = context.clock.uptime()
        var next = AlertChoice(defaults: context.settings())
        let token = AlertRuleBuilder.defaultToken(for: current, choice: next)
        next.scope = token.scope
        next.portDetail = token.detail
        if let picked, picked.app == current.processPath, (0..<Self.remembersPick).contains(context.clock.now().timeIntervalSince(picked.at)),
            offers(picked.lifetime, for: current)
        {
            next.lifetime = picked.lifetime
        }
        if !offers(next.lifetime, for: current) { next.lifetime = AlertRuleBuilder.fallbackLifetime(for: current) }
        choice = next
        return .shown(current)
    }
    /// Makes the next `syncFront` treat the alert in front as new, even with the same id. With an empty queue there is nothing to treat as
    /// new, so that `syncFront` reports no change and the countdown fields keep their last values until the next alert.
    func forgetFront() { lastCurrent = nil }

    /// The person picked how long the answer lasts.
    public func pick(_ lifetime: LifetimeOption) {
        choice.lifetime = lifetime
        picked = current.flatMap { lifetime == .forever ? nil : (lifetime, $0.processPath, context.clock.now()) }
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
