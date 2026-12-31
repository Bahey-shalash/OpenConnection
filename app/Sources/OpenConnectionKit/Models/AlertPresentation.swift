import Foundation
import PolicyCore

/// What the connection alert shows that depends on the request or the queue: how many scope rows, the warnings, the code line, the countdown
/// sentence and the count of waiting alerts. The views draw these as they are.
public enum AlertPresentation {
    /// Scope rows shown before D is pressed (or while "Always show port and protocol choices" is off), and the most shown after.
    static let tokenLimit = 5, revealedTokenLimit = 8

    /// The scope rows to show: with `revealed` also the port and protocol variants of the domain and subnet rows, up to the revealed limit.
    /// The one the answer counts for (`chosen`) and "Any connection" are always there.
    static func tokens(for request: AlertRequest, revealed: Bool, chosen: String) -> [AlertToken] {
        func stays(_ token: AlertToken) -> Bool { token.id == chosen || token.scope == .anyServer }
        let all = AlertRuleBuilder.tokens(for: request).filter { revealed || !$0.advanced || stays($0) }
        var room = (revealed ? revealedTokenLimit : tokenLimit) - all.filter(stays).count
        return all.filter { token in
            guard !stays(token) else { return true }
            room -= 1
            return room >= 0
        }
    }

    /// How an alert that waits for no answer is settled by itself: a program that failed its identity check is always denied, others
    /// follow the setting.
    static func automaticAction(for request: AlertRequest, configured: TimeoutAction) -> TimeoutAction {
        request.signatureIssue != nil ? .deny : configured
    }
    /// "Automatically allowed in 12 seconds", for the countdown strip.
    static func countdownText(_ action: TimeoutAction, seconds: Int) -> String {
        switch action {
        case .allow: tr("Automatically allowed in %lld seconds", count: seconds)
        case .deny: tr("Automatically blocked in %lld seconds", count: seconds)
        case .cancel: tr("Automatically cancelled in %lld seconds", count: seconds)
        }
    }

    // MARK: the question

    /// The line between the program and the server: what the program asks for.
    static func requestText(for request: AlertRequest) -> String {
        if request.isLate { return request.direction == .incoming ? tr("wanted to accept a connection from") : tr("wanted to connect to") }
        return request.direction == .incoming ? tr("wants to accept a connection from") : tr("wants to connect to")
    }
    /// The small line under the server: its address when a name stands above, the port and protocol, and whether it is in the local network.
    static func destinationDetail(for request: AlertRequest) -> String {
        var parts: [String] = []
        if request.bestName != nil { parts.append(request.remoteAddress) } else if let guess = probableName(of: request) { parts.append(guess) }
        if let port = AlertRuleBuilder.portPhrase(request) { parts.append(port) }
        if request.isLocalNetwork { parts.append(tr("local network")) }
        return parts.joined(separator: " · ")
    }
    /// "probably time.example.com" for a bare address somebody looked up lately, or nil. An address with many names says nothing about this one.
    private static func probableName(of request: AlertRequest) -> String? {
        guard (1...3).contains(request.suspectedHostnames.count) else { return nil }
        return tr("probably %@", request.suspectedHostnames.formatted(.list(type: .or)))
    }
    /// "Asked 12 times", or nil when the program asked once. The one answer goes to all of them.
    static func attemptsText(for request: AlertRequest) -> String? {
        guard let attempts = request.attempts, attempts > 1 else { return nil }
        return tr("Asked %lld times", count: attempts)
    }

    // MARK: how long the answer lasts

    /// When the answer stops applying, in words: the time for a duration, the event for the other lifetimes. `now` is when it would be given.
    static func expiryText(
        _ lifetime: LifetimeOption, processName: String, now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        switch lifetime {
        case .once: return tr("Only this time. No rule is saved, so the app asks again.")
        case .forever: return tr("Does not expire. You can change it under Rules.")
        case .untilQuit: return tr("Ends when %@ quits.", processName)
        case .untilLogout: return tr("Ends when you log out.")
        case .untilRestart: return tr("Ends when the Mac restarts.")
        case .duration(let seconds):
            let end = now.addingTimeInterval(seconds)
            var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            let time = end.formatted(style.hour().minute())
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: end)).day ?? 0
            if days == 0 { return tr("Ends today at %@.", time) }
            if days == 1 { return tr("Ends tomorrow at %@.", time) }
            style = style.day().month(.wide)
            if calendar.component(.year, from: end) != calendar.component(.year, from: now) { style = style.year() }
            return tr("Ends on %@ at %@.", end.formatted(style), time)
        }
    }

    /// Why the connection is blocked already although nobody answered. nil while it waits.
    static func lateNotice(for request: AlertRequest) -> String? {
        guard request.isLate else { return nil }
        return request.waitedForFocus
            ? tr("Your Focus was on, so this connection was blocked. Your answer counts from the next try on.")
            : tr("macOS could not wait longer, so this connection was blocked. Your answer counts from the next try on.")
    }

    /// The Warnings tab: one sentence for each thing that makes this alert unusual.
    static func warnings(for request: AlertRequest) -> [String] {
        var warnings: [String] = []
        if request.evidenceUnresolved {
            warnings.append(
                tr("Your rules give no clear answer for this connection, so OpenConnection asks you.") + " "
                    + (request.limitations.first.map(DecisionLimitationText.text) ?? ""))
        }
        if request.verifiedHostnames.isEmpty, let asserted = request.assertedHostname {
            warnings.append(tr("The application claims the name %@, but no DNS lookup confirms it. The address is shown instead.", asserted))
        }
        if request.askRuleID != nil { warnings.append(tr("You see this question because one of your rules says to ask.")) }
        if let name = request.bestName, name.hasPrefix("xn--") || name.contains(".xn--") {
            warnings.append(tr("%@ is an internationalized name. Check the spelling carefully.", name))
        }
        return warnings
    }
    /// The Warnings tab's label: with the count when there are warnings.
    static func warningsTitle(count: Int) -> String { count == 0 ? tr("Warnings") : tr("Warnings (%lld)", count) }

    /// The Code row: who signed the program, as far as it is known.
    static func codeText(for request: AlertRequest) -> String {
        switch (request.processTeam, request.processCodeID) {
        case let (team?, code?): tr("Signed by team %@, %@", team, code)
        case let (team?, nil): tr("Signed by team %@", team)
        case let (nil, code?): tr("%@, no developer team", code)
        default: tr("No code identity. A path rule will be made.")
        }
    }
    /// The Connection row: protocol, direction and port ("TCP · outgoing · port 443").
    static func connectionText(for request: AlertRequest) -> String {
        tr("%@ · %@ · port %@", request.transport.title, request.direction.title.lowercased(), request.remotePort.map(String.init) ?? tr("unknown"))
    }
    /// The Address row, with a note for an address in the local network.
    static func addressText(for request: AlertRequest) -> String {
        request.isLocalNetwork ? tr("%@ (local network)", request.remoteAddress) : request.remoteAddress
    }

    /// The subtitle of the Connection Alerts page: how many alerts wait.
    static func pendingSubtitle(count: Int) -> String { count == 0 ? tr("No questions right now") : tr("%lld questions waiting", count: count) }
    /// The corner badge's tooltip.
    static func pendingBadgeHelp(count: Int) -> String { tr("%lld questions waiting. Click to answer.", count: count) }
    /// What a screen reader says for the corner badge.
    static func pendingBadgeLabel(count: Int) -> String { tr("%lld questions waiting", count: count) }
}

/// The core engine's notes on a decision it could not make, as the Warnings tab shows them. The engine writes them for developers; the alert shows
/// plain words from the catalogue instead. A note this table does not know is shown as the engine wrote it.
enum DecisionLimitationText {
    /// Every note the policy core can attach (`Verdict.swift` and `NameEvaluation.swift`), with what the alert says instead.
    static let texts: [(note: String, shown: String)] = [
        (
            "Trusted-signature information is missing; an allow requirement cannot be treated as satisfied",
            "The app’s signature could not be checked, so a rule that needs it cannot allow this."
        ),
        (
            "Comparator-equal or unclassified executable-pattern candidates disagree; vendor Set tie order is not established",
            "Two of your rules fit this app equally well and say different things."
        ),
        (
            "A tied once-rule cannot be consumed without a unique selected rule",
            "More than one one-time rule fits, so none of them was used up."
        ),
        (
            "Executable identifying-property classes are unavailable in this schema; possible recovered pattern ranks were retained",
            "Some details needed to tell which app rule fits best are missing."
        ),
        (
            "Matching candidates share a verdict; the first in rule-list order is credited, as the vendor did in the runtime comparison (T1c)",
            "Several rules fit and agree. The first one in the list counts."
        ),
        (
            "A stored code requirement is unsatisfied; Silent Deny denies without an alert (spec row 21, T4)",
            "The app’s signature does not match what a rule expects, so the connection is blocked without a question."
        ),
        (
            "A stored code requirement is unsatisfied; the flow goes to the identity alert (spec row 21, T4)",
            "The app’s signature does not match what a rule expects, so OpenConnection asks you."
        ),
        (
            "Vendor Silent Allow also consults stored code requirements; enable Options.alertOnUnsatisfiedStoredRequirement to model it (spec row 21, Medium)",
            "A rule expects a certain app signature. It was not checked before this connection was allowed."
        )
    ]
    static func text(_ note: String) -> String { texts.first { $0.note == note }.map { tr($0.shown) } ?? note }
}
