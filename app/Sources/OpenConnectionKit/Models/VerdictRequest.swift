import Foundation
import PolicyCore

/// One click on a verdict: what was asked, of what, and the connections behind it. Nobody makes a connection up.
struct VerdictRequest {
    var action: Action
    var duration: VerdictDuration
    var level: MonitorLevel
    /// The name or address clicked; for a whole program only what it is called.
    var title: String
    /// The one program clicked, when it is one.
    var program: String?
    /// The helper of a row "App via helper".
    var via: String?
    /// The connections the row or menu stands for; none where none is at hand.
    var connections: [MonitorConnection] = []
    /// What decided about the site is known to be an entry of a list.
    var isListed = false

    /// The one program these connections are from, when they are one's. The row of a whole program names it itself.
    static func program(of connections: [MonitorConnection], level: MonitorLevel) -> String? {
        let paths = Set(connections.map(\.processPath))
        return level == .process || paths.count == 1 ? connections.first?.processPath : nil
    }

    /// The rule as asked for, before it is ranked against the rules in force. A block names the program and its helper by path, and the ranking
    /// adds their signatures; `naming` says how an allow names them (`RuleRepository.pattern(for:)`).
    func draft(at now: Date, session: () -> String?, naming: (String) -> IdentityPattern = { IdentityPattern(path: $0) }) throws -> Rule {
        let naming = action == .deny ? { IdentityPattern(path: $0) } : naming
        let priority = duration == .permanent ? RulePriority.regular : RulePriority.high
        var rule = Rule(id: TemporaryVerdicts.originPrefix + UUID().uuidString, action: action, priority: priority)
        rule.process = program.map(naming)
        if let via, rule.process != nil { rule.helper = naming(via) }
        switch level {
        case .process: break
        case .domain: rule.destination = Destination(.domain, title)
        case .host: rule.destination = Destination(.host, title)
        case .address: rule.destination = Destination(.ip, title)
        }
        if level == .process, program?.isEmpty != false { throw StoreError.invalid(tr("The application's path is unknown.")) }
        // For a whole program "blocked" has to mean blocked, whatever was allowed one place at a time: the rank of the Apps page. No deny passes a list.
        if duration == .permanent, level == .process, action == .deny { rule.priority = RulePriority.extraHigh }
        rule.notes = tr("Set with “Allow” or “Block”.")
        switch duration {
        case .fiveMinutes: rule.lifetime = Lifetime(.untilDate, deadline: now.addingTimeInterval(TemporaryVerdicts.duration))
        case .untilLogout:
            guard let session = session() else { throw StoreError.invalid(tr("The login session is not known, so Until Logout is not available.")) }
            rule.lifetime = Lifetime(.untilLogout, token: session)
        case .permanent: rule.id = UUID().uuidString  // permanent verdicts are ordinary rules, not timers
        }
        return rule
    }
}
