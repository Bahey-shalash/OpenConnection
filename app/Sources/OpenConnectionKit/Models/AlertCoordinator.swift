import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Runs the alert jobs against one queue: the queue, the countdown, answering, the identity panel and cancelling. It decides the order
/// (what happens when an answer lands or a second passes) and keeps the status line. The forwarding members are the surface views still use.
@MainActor @Observable public final class AlertCoordinator {
    public let context: AlertContext
    public let queue: AlertQueue
    public let countdown = AlertCountdown()
    public let identity: AlertIdentityReview
    public let cancellation: AlertCancellation
    private let answering: AlertAnswering
    public private(set) var status = "No service connected."
    public private(set) var busy = false
    public private(set) var autoDecisions: [(request: AlertRequest, action: Action)] = []
    public var onAnswered: ((AlertRequest, Action, Rule?) -> Void)?

    public init(clock: any WallClock = SystemClock()) {
        let context = AlertContext(clock: clock)
        let queue = AlertQueue(context: context)
        self.context = context
        self.queue = queue
        identity = AlertIdentityReview(context: context, queue: queue)
        cancellation = AlertCancellation(context: context, queue: queue)
        answering = AlertAnswering(context: context, queue: queue)
    }

    // MARK: the queue

    /// Fetches prompts from the source and merges them. Local-only requests stay pending.
    public func refresh() async {
        guard let source = context.source else { return }
        do {
            let added = queue.merge(try await source.fetchRequests())
            status = "\(queue.pending.count) pending"
            for r in added { queue.announce(r) }
            syncFront()
        } catch { status = "Could not read prompts: \(error)" }
    }
    public func enqueue(_ request: AlertRequest) {
        guard queue.add(request) else { return }
        queue.announce(request)
        syncFront()
    }
    private func syncFront() {
        switch queue.syncFront() {
        case .unchanged: break
        case .emptied: countdown.stop()
        case .shown(let request): countdown.restart(for: request, settings: context.settings())
        }
    }
    /// The alert in front left, or changed: what is in front now starts afresh.
    private func frontLeft() {
        queue.forgetFront()
        syncFront()
    }

    // MARK: answering

    /// Keyboard confirmation is ignored for the first second so a key pressed for something else cannot answer an alert.
    public func keyboardConfirm(_ action: Action) async {
        guard let shownAt = queue.shownAt, context.clock.now().timeIntervalSince(shownAt) >= 1 else { return }
        await submit(action)
    }
    public func submit(_ action: Action) async { await submit(AlertAnswer(action: action)) }
    private func submit(_ answer: AlertAnswer) async {
        guard let request = queue.current, !busy, answer.action == .allow || answer.action == .deny else { return }
        busy = true
        defer { busy = false }
        let pathOnly = identity.matchesByPathOnly(request) || context.settings().preferPathBasedRules
        switch await answering.send(answer, for: request, pathOnly: pathOnly) {
        case .kept(let message): status = message
        case .stale(let message):
            frontLeft()
            status = message
        case .answered(let message, let rule):
            status = message
            frontLeft()
            onAnswered?(request, answer.action, rule)
        }
    }
    /// Closes the alert locally without an answer. The service applies its own expiry.
    public func dismissCurrent() {
        guard let request = queue.current else { return }
        queue.remove([request.id])
        status = "Dismissed \(request.processName) without an answer. The service decides when it expires."
        frontLeft()
    }

    // MARK: the countdown

    /// Advances the countdown by one second. Call once per second from a timer.
    public func tick() async {
        guard let request = queue.current, countdown.advance() else { return }
        let settings = context.settings()
        let action: TimeoutAction = request.signatureIssue != nil ? .deny : settings.timeoutAction
        // The automatic answer saves an Until Quit rule when it can, as the timer's own origin.
        var automatic = AlertChoice(defaults: settings)
        let token = AlertRuleBuilder.defaultToken(for: request, choice: automatic)
        automatic.scope = token.scope
        automatic.portDetail = token.detail
        automatic.lifetime = AlertRuleBuilder.lifetimes(for: request).contains(.untilQuit) ? .untilQuit : .once
        queue.choice = automatic
        switch action {
        case .allow, .deny:
            let verdict: Action = action == .allow ? .allow : .deny
            await submit(AlertAnswer(action: verdict, origin: .timer(sendsRule: countdown.failures == 0)))
            if queue.current?.id == request.id {
                // The answer did not go through (busy, no rule, rejected or no connection). `submit` has put the reason in `status`.
                countdown.retryNextTick()
            } else if !queue.pending.contains(where: { $0.id == request.id }) {
                autoDecisions.append((request, verdict))
                if context.notificationsEnabled(.alertTimeout) {
                    context.notifier?.post(
                        kind: .alertTimeout, title: verdict == .allow ? "Connection allowed automatically" : "Connection denied automatically",
                        body: "\(request.processName) → \(request.displayHost)")
                }
            }
        case .cancel: dismissCurrent()
        }
    }

    // MARK: cancelling

    private func apply(_ outcome: AlertCancellation.Outcome) {
        status = outcome.status
        if outcome.queueChanged { frontLeft() }
    }
    /// Cancels the current attempt. With `all`, every other pending attempt of that process goes too. The service has no cancel
    /// call yet, so the attempts are dropped here and the service's own expiry denies them.
    public func cancelCurrent(all: Bool = false) {
        guard let request = queue.current else { return }
        apply(cancellation.cancelLocally(request, all: all))
    }
    public func cancel(all: Bool) async {
        guard let request = queue.current else { return }
        apply(await cancellation.cancel(request, all: all))
    }
    public func cancelAllEnded() async { apply(await cancellation.cancelAllEnded()) }

    // MARK: identity problems

    public func resolveIdentity(_ action: IdentityChangeAction) async {
        guard let request = queue.current, let source = context.source, !busy, request.identityChange != nil else { return }
        busy = true
        defer { busy = false }
        let outcome = await identity.resolve(request, action: action, source: source)
        if let message = outcome.status { status = message }
        if outcome.queueChanged { frontLeft() }
        if let verdict = outcome.answered { onAnswered?(request, verdict, nil) }
    }
    /// Extra-high priority deny rule for every connection of this process, then the verdict.
    public func denyAnyConnection() async {
        guard queue.current != nil else { return }
        queue.choice.scope = .anyServer
        queue.choice.portDetail = .anyPortAndProtocol
        queue.choice.lifetime = .forever
        await submit(AlertAnswer(action: .deny, priority: 2))
    }
    public func disableIdentityCheck() {
        guard let request = queue.current else { return }
        status = identity.disableCheck(for: request)
    }

    // MARK: forwarding for views and the composition root

    public var pending: [AlertRequest] { queue.pending }
    public var generalAlerts: [GeneralAlert] { queue.generalAlerts }
    public var current: AlertRequest? { queue.current }
    public var queuedBehind: Int { queue.queuedBehind }
    public var currentGeneral: GeneralAlert? { queue.currentGeneral }
    public var nextKind: AlertKind? { queue.nextKind }
    public var choice: AlertChoice {
        get { queue.choice }
        set { queue.choice = newValue }
    }
    public var isMinimized: Bool { queue.isMinimized }
    public var keepMinimized: Bool {
        get { queue.keepMinimized }
        set { queue.keepMinimized = newValue }
    }
    public var shownAt: Date? { queue.shownAt }
    public var selectedTokenID: String { queue.selectedTokenID }
    public func select(_ token: AlertToken) { queue.select(token) }
    public func minimize() { queue.minimize() }
    public func restore() { queue.restore() }
    public func postGeneral(_ alert: GeneralAlert) { queue.post(alert) }
    public func dismissGeneral(_ id: UUID) { queue.dismissGeneral(id) }
    public var remainingSeconds: Int? { countdown.remainingSeconds }
    public var totalSeconds: Int? { countdown.totalSeconds }
    public func cancelAutomaticConfirmation() { countdown.cancel() }
    public var terminated: Set<String> { cancellation.terminated }
    public func processDidTerminate(_ identifier: String) { cancellation.processDidTerminate(identifier) }
    public func isTerminated(_ r: AlertRequest) -> Bool { cancellation.isTerminated(r) }
    public var hasEnded: Bool { cancellation.hasEnded }
    public func siblings(of r: AlertRequest) -> [AlertRequest] { cancellation.siblings(of: r) }
    public var identityCheckDisabled: Set<UUID> { identity.identityCheckDisabled }
    public func identityViaService(_ r: AlertRequest) -> Bool { identity.identityViaService(r) }
    public func identityPanelVisible(_ r: AlertRequest) -> Bool { identity.identityPanelVisible(r) }
    public var source: (any PromptSource)? {
        get { context.source }
        set { context.source = newValue }
    }
    public var authoring: (any RuleAuthoring)? {
        get { context.authoring }
        set { context.authoring = newValue }
    }
    public var settings: () -> AppSettings.Alert {
        get { context.settings }
        set { context.settings = newValue }
    }
    public var activeProfileID: () -> String? {
        get { context.activeProfileID }
        set { context.activeProfileID = newValue }
    }
    public var sessionUserID: () -> UInt32? {
        get { context.sessionUserID }
        set { context.sessionUserID = newValue }
    }
    public var markNewRulesUnapproved: () -> Bool {
        get { context.markNewRulesUnapproved }
        set { context.markNewRulesUnapproved = newValue }
    }
    public var clock: any WallClock {
        get { context.clock }
        set { context.clock = newValue }
    }
    public var notifier: (any UserNotifying)? {
        get { context.notifier }
        set { context.notifier = newValue }
    }
    public var notificationsEnabled: (NotificationKind) -> Bool {
        get { context.notificationsEnabled }
        set { context.notificationsEnabled = newValue }
    }
    public var appIsActive: () -> Bool {
        get { context.appIsActive }
        set { context.appIsActive = newValue }
    }
    public var newNetworkPending: () -> Bool {
        get { context.newNetworkPending }
        set { context.newNetworkPending = newValue }
    }
}
