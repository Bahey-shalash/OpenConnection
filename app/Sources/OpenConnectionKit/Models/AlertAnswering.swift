import AgentClient
import Foundation
import PolicyCore
import PolicyWire

/// One answer to an alert: the verdict, and who gave it.
struct AlertAnswer: Equatable {
    /// A person clicked, or the timer ran out. A timer answer that already failed once is sent without a rule.
    enum Origin: Equatable {
        case person
        case timer(sendsRule: Bool)
    }
    var action: Action
    /// Extra priority for the rule (the deny-any-connection panel).
    var priority = 0
    /// The rule covers the app with every helper, not only the one that asked (the deny-any-connection panel).
    var everyHelper = false
    var origin = Origin.person
    /// What the answer counts for, when that is not what is chosen in the question: the timer has its own.
    var choice: AlertChoice?
    /// Whom the answer is about.
    func subject(of request: AlertRequest) -> String { everyHelper ? request.processName : request.whoAsks }
    var isAutomatic: Bool { origin != .person }
    var sendsRule: Bool { if case .timer(let sends) = origin { sends } else { true } }
}

/// Sends an answer: builds the rule from the choice, answers through the source and saves the rule where it belongs.
@MainActor final class AlertAnswering {
    /// How an answer ended. Each case carries the status text.
    enum Outcome {
        /// Nothing changed: the alert is still waiting.
        case kept(String)
        /// The source no longer knows this alert, and it left the queue.
        case stale(String)
        /// The alert was answered and left the queue. `storedID` is the saved rule's, which the service may have named itself.
        /// `unsaved` says why a rule that was to be saved was not.
        case answered(String, rule: Rule?, storedID: String?, unsaved: String? = nil)
    }
    private let context: AlertContext
    private let queue: AlertQueue
    init(context: AlertContext, queue: AlertQueue) {
        self.context = context
        self.queue = queue
    }

    func send(_ answer: AlertAnswer, for request: AlertRequest, pathOnly: Bool) async -> Outcome {
        var rule: Rule?
        // What is chosen may change while the answer is on its way, and what counts is what was sent.
        let choice = answer.choice ?? queue.choice
        do {
            if answer.sendsRule {
                rule = try AlertRuleBuilder.rule(
                    for: request, action: answer.action, choice: choice, activeProfileID: context.activeProfileID(), now: context.clock.now(),
                    priority: answer.priority, pathOnly: pathOnly, automatic: answer.isAutomatic, ownerUserID: context.sessionUserID(),
                    everyHelper: answer.everyHelper)
                if let asking = request.askRuleID.flatMap({ (context.authoring as? RuleRepository)?.rule($0) }) {
                    rule = rule.map { AlertRuleBuilder.named($0, like: asking) }
                }
            }
        } catch {
            return .kept(tr("%@ Choose another duration, or change what your answer counts for.", errorText(error)))
        }
        let approved = AlertRuleBuilder.approval(for: choice, automatic: answer.isAutomatic, markNewRulesUnapproved: context.markNewRulesUnapproved())
        return request.isLate
            ? sendLate(answer, for: request, rule: rule, approved: approved)
            : await sendNow(answer, for: request, rule: rule, approved: approved, pathOnly: pathOnly)
    }
    /// The program waits: the answer goes to the service, with the rule when it keeps rules itself.
    private func sendNow(_ answer: AlertAnswer, for request: AlertRequest, rule: Rule?, approved: Bool, pathOnly: Bool) async -> Outcome {
        let source = context.source
        let serviceStores = await source?.storesRules(for: request) ?? false
        var outcome = PromptOutcome()
        do {
            if let source {
                // An app known by its location only has no signature to check later.
                let stored = serviceStores && !context.editingLocked ? rule : nil
                outcome = try await source.respond(to: request, action: answer.action, rule: stored, rememberIdentity: stored.map { _ in !pathOnly })
            }
        } catch {
            if case AgentClientError.service(.stalePrompt) = error {
                if queue.turnLate(request.id) { return .kept(tr("Your answer came a moment too late. Answer again, and it counts from the next try on.")) }
                queue.remove([request.id])
                return .stale(tr("That connection was already answered or has expired."))
            }
            return .kept(Self.describe(error, serviceStores: serviceStores && rule != nil))
        }
        queue.remove([request.id])
        var message = Self.said(answer, about: request)
        var storedID: String?
        var unsaved: String?
        if let rule {
            let kept = keep(rule, from: request, approved: approved, serviceStores: serviceStores, outcome: outcome)
            message += " " + kept.text
            storedID = kept.ruleID
            if !kept.saved { unsaved = kept.text }
        }
        return .answered(message, rule: rule, storedID: storedID, unsaved: unsaved)
    }
    /// Nobody waits for this answer any more, so all it can be is a rule.
    private func sendLate(_ answer: AlertAnswer, for request: AlertRequest, rule: Rule?, approved: Bool) -> Outcome {
        guard let rule, let authoring = context.authoring else { return .kept(tr("The app gave up waiting. Choose how long your answer should last.")) }
        do {
            var saved: Rule?
            try context.recording(tr("Answer")) { saved = try authoring.add(Self.rules(for: rule, from: request), approved: approved).first }
            queue.remove([request.id])
            return .answered(Self.said(answer, about: request), rule: rule, storedID: saved?.id)
        } catch { return .kept(tr("The rule was not saved: %@", errorText(error))) }
    }
    /// What an answer that counted did.
    private static func said(_ answer: AlertAnswer, about request: AlertRequest) -> String {
        let (app, place) = (answer.subject(of: request), request.displayHost)
        return switch (request.direction == .incoming, request.isLate, answer.action == .allow) {
        case (false, false, true): tr("Allowed %@ to %@.", app, place)
        case (false, false, false): tr("Blocked %@ from connecting to %@.", app, place)
        case (false, true, true): tr("%@ can connect to %@ from its next try on.", app, place)
        case (false, true, false): tr("%@ stays blocked from connecting to %@.", app, place)
        case (true, false, true): tr("Allowed %@ to accept a connection from %@.", app, place)
        case (true, false, false): tr("Blocked %@ from accepting a connection from %@.", app, place)
        case (true, true, true): tr("%@ can accept connections from %@ from the next try on.", app, place)
        case (true, true, false): tr("%@ stays blocked from accepting connections from %@.", app, place)
        }
    }
    /// A block of a developer's program is two rules, here as in the service.
    private static func rules(for rule: Rule, from request: AlertRequest) -> [Rule] {
        RulePair.rules(for: rule, path: request.processPath, helperPath: request.helperPath)
    }
    /// The rule goes to the service with the answer, or to the local repository. Returns what to add to the status text, and the saved rule's ID.
    private func keep(_ rule: Rule, from request: AlertRequest, approved: Bool, serviceStores: Bool, outcome: PromptOutcome)
        -> (text: String, ruleID: String?, saved: Bool)
    {
        guard serviceStores, !context.editingLocked else {
            do {
                var saved: Rule?
                try context.recording(tr("Answer")) {
                    saved = try context.authoring?.add(Self.rules(for: rule, from: request), approved: approved).first
                }
                return (approved ? tr("Rule saved.") : tr("Rule saved. It waits under New until you have looked at it."), saved?.id, true)
            } catch { return (tr("Your answer was applied once, but the rule was not saved: %@", errorText(error)), nil, false) }
        }
        var message =
            outcome.ruleStored
            ? tr("Rule saved by the service.") : tr("The service answered but did not store the rule: %@.", outcome.ruleError ?? tr("unknown reason"))
        if outcome.ruleStored, let id = outcome.ruleID, !approved { context.authoring?.markUnapprovedWhenSeen(id) }
        if outcome.ruleStored, let kept = outcome.codeRequirementsStored, !kept.isEmpty { message += " " + tr("The app's signature was remembered.") }
        return (message, outcome.ruleStored ? outcome.ruleID : nil, outcome.ruleStored)
    }
    /// A readable message for a failed answer. A rejected rule leaves the prompt pending, so say so.
    static func describe(_ error: any Error, serviceStores: Bool) -> String {
        if case AgentClientError.service(let reply) = error {
            switch reply {
            case .invalid(let why):
                return serviceStores
                    ? tr(
                        """
                        The service did not accept the rule: %@. The connection is still waiting. Choose another duration, change what your \
                        answer counts for, or answer with Once.
                        """,
                        why)
                    : tr(
                        """
                        The service did not accept the answer: %@. The connection is still waiting. Choose another duration, change what your \
                        answer counts for, or answer with Once.
                        """,
                        why)
            case .unauthorized: return tr("The service refused this change: this user may not write rules. The connection is still waiting.")
            case .storageFailure: return tr("The service could not save the answer. The connection is still waiting.")
            case .stopped, .unavailable: return tr("The service is not available. The connection is still waiting.")
            default: return tr("The service did not confirm your answer. Try again. (%@)", ServiceText.describe(reply))
            }
        }
        return tr("The service did not confirm your answer. Try again. (%@)", errorText(error))
    }
}
