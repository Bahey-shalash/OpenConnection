import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Runs the alert jobs against one queue: the queue, the countdown, answering, the identity panel and cancelling. It decides the order
/// (what happens when an answer lands or a second passes) and keeps the status line. Views read the jobs themselves.
@MainActor @Observable public final class AlertCoordinator {
    public let context: AlertContext
    public let queue: AlertQueue
    public let countdown = AlertCountdown()
    public let identity: AlertIdentityReview
    public let cancellation: AlertCancellation
    public let keyboard = AlertKeyboard()
    private let answering: AlertAnswering
    public private(set) var status = tr("No service connected.")
    /// Why the question in front is still there after an answer. It goes with the question or with the next try.
    public private(set) var problem: String?
    public private(set) var busy = false
    /// What was answered last, until questions start again after none was waiting.
    public private(set) var receipt: AlertReceipt?
    /// The answer to the last question, for the seconds its window stays to say what the click did.
    private(set) var parting: AlertReceipt?
    /// The pointer is on that line: it may not go away under it.
    @ObservationIgnored var holdsParting = false
    static let partingTime: TimeInterval = 4
    @ObservationIgnored private var partings = 0
    /// Counts the questions that came, so that a window the person closed opens again for a new one.
    private(set) var arrivals = 0
    /// When the last answers were given, for `isFlooded`.
    @ObservationIgnored private var answeredAt: [Date] = []
    private(set) var isFlooded = false
    /// The questions that were closed when apps were to stop asking, until the service took that.
    @ObservationIgnored private var closedUnanswered: [AlertRequest] = []
    /// Tells two answers apart that did the same.
    private(set) var answersGiven = 0
    /// How many answers did not go through. The same reason twice is still news: without it a second press would seem to do nothing.
    private(set) var answersFailed = 0
    public private(set) var autoDecisions: [(request: AlertRequest, action: Action)] = []
    public var onAnswered: ((AlertRequest, Action, Rule?) -> Void)?
    /// The time of the click or key that let something through last: it cannot answer twice.
    @ObservationIgnored private var usedInput: TimeInterval?
    /// How long Block and Allow take no click after another question came to the front, or after the answer came to count for longer.
    static let settle: TimeInterval = 0.5
    /// True just after another question came to the front: it took the place of the one before, with its buttons under the pointer, so a click
    /// (or the second half of a double-click) meant for that one must not answer this one. Also when macOS gave the connection up, and Once
    /// became two hours. The view dims the buttons and calls `settle()`.
    public private(set) var isSettling = false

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
        do { take(try await source.fetchRequests()) } catch { status = tr("The questions could not be read. %@", errorText(error)) }
    }
    /// Merges all the questions that wait at the source now. The poll hands in what it fetched itself.
    func take(_ waiting: [AlertRequest]) {
        let wasIdle = queue.current == nil
        let added = queue.merge(waiting)
        came(added.count, afterNone: wasIdle)
        status = tr("%lld waiting", queue.pending.count)
        for r in added { queue.announce(r) }
        syncFront()
    }
    public func enqueue(_ request: AlertRequest) {
        let wasIdle = queue.current == nil
        guard queue.add(request) else { return }
        came(1, afterNone: wasIdle)
        queue.announce(request)
        syncFront()
    }
    /// Questions that waited for the end of a Focus: they join the others, with one notification for all.
    func review(_ held: [AlertRequest]) {
        let wasIdle = queue.current == nil
        let added = queue.addLate(held)
        guard !added.isEmpty else { return }
        came(added.count, afterNone: wasIdle)
        if !context.appIsActive(), context.notificationsEnabled(.connectionAlert) {
            context.notifier?.post(
                kind: .connectionAlert, title: tr("Your Focus ended"), body: tr("%lld questions waiting", count: added.count), target: .question())
        }
        syncFront()
    }
    private func came(_ count: Int, afterNone: Bool) {
        guard count > 0 else { return }
        arrivals += count
        if afterNone { (receipt, parting) = (nil, nil) }
    }
    /// The person asked for the question: it leaves its badge, and the keys answer it.
    func bringUp() {
        queue.restore()
        keyboard.take()
    }
    /// Keeps the line about the last answer for a moment. Returns when the window may close.
    func part() async {
        guard parting != nil else { return }
        partings += 1
        let mine = partings
        repeat { try? await context.clock.sleep(for: Self.partingTime) } while holdsParting && queue.nextKind == nil
        // A later answer's line has its own time, which this one must not cut short.
        guard mine == partings else { return }
        parting = nil
    }
    /// The rules changed: late questions they answer by now go.
    func rulesChanged() {
        queue.dropSettled()
        syncFront()
    }
    private func syncFront() {
        switch queue.syncFront() {
        case .unchanged: break
        case .emptied:
            countdown.stop()
            isSettling = false
            keyboard.leave()
        case .offerChanged: isSettling = true
        case .shown(let request):
            problem = nil
            countdown.restart(for: request, settings: context.settings(), now: context.clock.now())
            isSettling = true
        }
    }
    /// Whether the question in front has stood long enough for a click to be meant for it.
    private var takesClicks: Bool { queue.shownAt.map { context.clock.uptime() - $0 >= Self.settle } ?? false }
    /// Waits until the question in front takes clicks, then stops dimming its buttons.
    public func settle() async {
        while isSettling, let shownAt = queue.shownAt {
            let left = shownAt + Self.settle - context.clock.uptime()
            if left <= 0 {
                isSettling = false
            } else if (try? await context.clock.sleep(for: left)) == nil {
                return
            }
        }
    }
    /// The alert in front left, or changed: what is in front now starts afresh.
    private func frontLeft() {
        problem = nil
        queue.forgetFront()
        syncFront()
        // An empty queue reports no change here.
        if queue.current == nil { keyboard.leave() }
    }

    // MARK: answering

    /// Puts a waiting question in front.
    public func bringForward(_ id: UUID) {
        guard !busy else { return }
        problem = nil
        queue.bringForward(id)
        syncFront()
    }

    /// Keyboard confirmation is ignored for the first second so a key pressed for something else cannot answer an alert.
    public func keyboardConfirm(_ action: Action, by press: AnswerPress) async {
        guard let shownAt = queue.shownAt, context.clock.uptime() - shownAt >= 1 else { return }
        guard action == .deny || counts(press) else { return }
        await submit(action)
    }
    /// A click on Block or Allow of `request`. It does nothing just after the question came to the front, or when another one is in front by now (the card
    /// of the one before is still fading out).
    public func click(_ action: Action, on request: AlertRequest, by press: AnswerPress) async {
        guard takesClicks, request.id == queue.current?.id, action == .deny || counts(press) else { return }
        await submit(action)
    }
    /// Why `press` may not let anything through, or nil when it may. A click or key that may is used up.
    func refusal(of press: AnswerPress) -> String? {
        guard press.mayLetThrough(programsMay: context.programsMayAnswer(), used: usedInput) else {
            return tr("A program pressed that button, so it did not count. Press it yourself, or let programs do it in Settings > Security.")
        }
        usedInput = press.input?.time ?? usedInput
        return nil
    }
    /// Refuses a press that is not a person's: the question stays as it is, with the reason under it.
    private func counts(_ press: AnswerPress) -> Bool {
        guard let refusal = refusal(of: press) else { return true }
        // VoiceOver says a line that shows up or changes. The same one again has to be said for it.
        if problem == refusal { context.announce(refusal) }
        problem = refusal
        return false
    }
    public func submit(_ action: Action) async { await submit(AlertAnswer(action: action)) }
    /// True when the answer counted.
    @discardableResult private func submit(_ answer: AlertAnswer) async -> Bool {
        guard let request = queue.current, !busy, answer.action == .allow || answer.action == .deny else { return false }
        busy = true
        problem = nil
        queue.answering = request.id
        defer { (busy, queue.answering) = (false, nil) }
        let pathOnly = identity.matchesByPathOnly(request) || context.settings().preferPathBasedRules
        switch await answering.send(answer, for: request, pathOnly: pathOnly) {
        case .kept(let message):
            status = message
            problem = message
            answersFailed += 1
            syncFront()
            // Its connection may have ended while the answer was on its way.
            queue.answering = nil
            if queue.leftWhileAnswering { await refresh() }
        case .stale(let message):
            frontLeft()
            status = message
        case .answered(let message, let rule, let storedID, let unsaved):
            status = message
            if let rule, storedID != nil { queue.answerSaved(rule, to: request) }
            queue.dropSettled()
            frontLeft()
            receipt = AlertReceipt(
                app: answer.subject(of: request), processPath: request.processPath, place: request.displayHost, answered: answer.action, ruleID: storedID,
                reversible: answer.priority == 0, unsaved: unsaved)
            // The pointer may have left the line before this one unseen, when a question took its place.
            if queue.current == nil { (parting, holdsParting) = (receipt, false) }
            answersGiven += 1
            countAnswer()
            onAnswered?(request, answer.action, rule)
            return true
        }
        return false
    }
    /// Five answers within a few minutes, or as many questions waiting at once, are too many: then the question offers to stop asking.
    static let flood = 5, floodTime: TimeInterval = 300
    var offersToStopAsking: Bool { isFlooded || queue.pending.count >= Self.flood }
    private func countAnswer() {
        let now = context.clock.now()
        // Not what lies in the future, after the clock was set back.
        answeredAt = answeredAt.filter { (0..<Self.floodTime).contains(now.timeIntervalSince($0)) } + [now]
        isFlooded = answeredAt.count >= Self.flood
    }
    /// New apps are decided without a question from now on. What waits is closed: the apps try again by themselves. A failed identity check stays.
    func stopAsking() {
        let closed = queue.pending.filter { $0.signatureIssue == nil }
        closedUnanswered += closed
        queue.remove(closed.map(\.id))
        (answeredAt, isFlooded) = ([], false)
        frontLeft()
    }
    /// The service refused a change. It may have been the one that stopped the asking, so what was closed for it is read again.
    func changeRefused() {
        guard !closedUnanswered.isEmpty else { return }
        let wasIdle = queue.current == nil
        queue.reopen(closedUnanswered.map(\.id))
        // A late one was handed over once and no read lists it again.
        came(closedUnanswered.filter { $0.isLate && queue.add($0) }.count, afterNone: wasIdle)
        closedUnanswered = []
        syncFront()
        Task { await refresh() }
    }
    /// The service took everything that was changed here: what was closed for it stays closed.
    func changesTaken() { closedUnanswered = [] }
    /// Closes the alert locally without an answer. The service applies its own expiry.
    public func dismissCurrent() {
        guard let request = queue.current else { return }
        queue.remove([request.id])
        status =
            request.isLate
            ? tr("Closed the question about %@.", request.processName)
            : tr("The question about %@ was closed without an answer. Nothing gets through.", request.processName)
        frontLeft()
    }

    // MARK: the countdown

    /// Advances the countdown by one second. Call once per second from a timer.
    public func tick() async {
        // An answer on its way is the person's. The last second waits for it.
        guard let request = queue.current, !busy else { return }
        let settings = context.settings()
        // Switched off while it ran: the question stays. A failed identity check is counted down whatever the setting says.
        guard AlertCountdown.isWanted(for: request, settings: settings) else { return countdown.cancel() }
        guard countdown.advance() else { return }
        let action = AlertPresentation.automaticAction(for: request, configured: settings.timeoutAction)
        // The automatic answer saves an Until Quit rule when it can, as the timer's own origin.
        var automatic = AlertChoice(defaults: settings)
        let token = AlertRuleBuilder.defaultToken(for: request, choice: automatic)
        automatic.scope = token.scope
        automatic.portDetail = token.detail
        automatic.lifetime = AlertRuleBuilder.lifetimes(for: request).contains(.untilQuit) ? .untilQuit : .once
        switch action {
        case .allow, .deny:
            let verdict: Action = action == .allow ? .allow : .deny
            let answered = await submit(AlertAnswer(action: verdict, origin: .timer(sendsRule: countdown.failures == 0), choice: automatic))
            if queue.current?.id == request.id {
                // The answer did not go through (busy, no rule, rejected or no connection). `submit` has put the reason in `status`.
                countdown.retryNextTick()
            } else if answered {
                autoDecisions.append((request, verdict))
                if context.notificationsEnabled(.alertTimeout) {
                    context.notifier?.post(
                        kind: .alertTimeout, title: verdict == .allow ? tr("Connection allowed automatically") : tr("Connection blocked automatically"),
                        body: request.route, target: .app(path: request.processPath))
                }
            }
        case .cancel: dismissCurrent()
        }
    }

    // MARK: cancelling

    private func apply(_ outcome: AlertCancellation.Outcome) {
        status = outcome.status
        problem = outcome.status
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

    public func resolveIdentity(_ action: IdentityChangeAction, by press: AnswerPress) async {
        guard let request = queue.current, let source = context.source, !busy, request.identityChange != nil else { return }
        guard action == .denyAnyConnection || counts(press) else { return }
        busy = true
        queue.answering = request.id
        defer { (busy, queue.answering) = (false, nil) }
        let outcome = await identity.resolve(request, action: action, source: source)
        if let message = outcome.status { status = message }
        problem = outcome.status
        // The question is gone, and the line under it with it.
        if outcome.unsaved { queue.post(GeneralAlert(title: tr("The block was not saved"), message: status)) }
        if outcome.queueChanged {
            receipt = nil
            frontLeft()
        } else {
            answersFailed += 1
        }
        if let verdict = outcome.answered { onAnswered?(request, verdict, nil) }
    }
    /// Extra-high priority deny rule for every connection of this process, then the verdict.
    public func denyAnyConnection() async {
        guard queue.current != nil else { return }
        // Beside what is chosen: a failed try must not leave "any server, for good" picked for an Allow.
        var block = queue.choice
        (block.scope, block.portDetail, block.lifetime) = (.anyServer, .anyPortAndProtocol, .forever)
        await submit(AlertAnswer(action: .deny, priority: 2, everyHelper: true, choice: block))
    }
    public func disableIdentityCheck(by press: AnswerPress) {
        guard let request = queue.current, counts(press) else { return }
        status = identity.disableCheck(for: request)
    }
}
