import Foundation
import PolicyWire

/// What the owner reads about the access of other programs: the permissions, how long they last and what was done with them.
extension ProgramAccess {
    var title: String {
        switch self {
        case .readHistory: tr("Read your history")
        case .changeRules: tr("Change rules")
        case .changeSettings: tr("Change settings")
        case .reduceProtection: tr("Reduce your protection")
        }
    }
    var detail: String {
        switch self {
        case .readHistory: tr("Which apps connected where, and what they looked up.")
        case .changeRules: tr("Add, change and delete rules, groups and lists, and switch the profile. A new rule can also settle a question that is waiting.")
        case .changeSettings: tr("Settings, the mode and profiles, and erase the history.")
        case .reduceProtection:
            tr(
                """
                On top of changing rules or settings: turn protection off, go to a mode or profile that lets more through, allow every app \
                more than one server, or add online lists of rules.
                """)
        }
    }
    /// Completes "OpenConnection is trying to …" in the system's sheet.
    var reason: String {
        switch self {
        case .readHistory: tr("let other programs read your history")
        case .changeRules: tr("let other programs change your rules")
        case .changeSettings: tr("let other programs change your settings")
        case .reduceProtection: tr("let other programs reduce your protection")
        }
    }
}

extension ProgramAccessModel.Period {
    var title: String {
        switch self {
        case .hour: tr("In 1 hour")
        case .day: tr("In 1 day")
        case .week: tr("In 1 week")
        case .month: tr("In 30 days")
        }
    }
}

/// One line of the record: "Change rules", with "Terminal · refused · 3 times" under it.
extension ProgramAccessEntry {
    var title: String {
        if let permitted {
            guard let until = permitted.until, permitted.terminal || permitted.scripting else { return tr("You ended the access") }
            return tr("You gave access until %@", Self.text(until))
        }
        guard let operation = AgentOperation(rawValue: operation) else { return tr("Something this app does not know") }
        switch operation {
        case .proposeRule: return tr("Suggest a rule")
        case .prompts, .respond, .respondWithRule, .cancelPrompt, .cancelTerminatedPrompts, .resolveIdentityChange: return tr("Answer your questions")
        case .setActiveProfile: return tr("Switch the profile")
        case .eraseHistory: return tr("Erase the history")
        case .updateConfiguration: return changeTitle
        default:
            switch operation.authority.originCheck {
            case .access(let access): return access.title
            case .app: return tr("Something only this app may do")
            case .none, .recorded, .eachOperation: return tr("Look at the status")
            }
        }
    }
    /// One call can hold several changes. The one that needs the most names it.
    private var changeTitle: String {
        let kinds = Set(changes ?? [])
        if !kinds.isDisjoint(with: ["upsertProfile", "deleteProfile", "setOperationMode", "replaceConfiguration"]) {
            return ProgramAccess.changeSettings.title
        }
        return kinds == ["setActiveProfile"] ? tr("Switch the profile") : ProgramAccess.changeRules.title
    }
    var detail: String {
        let who: String? =
            switch origin {
            case .direct: nil
            case .terminal: tr("Terminal")
            case .guiScripting: tr("Script")
            }
        let how: String? =
            switch outcome {
            case .done: nil
            case .refused: tr("refused")
            case .failed: tr("did not work")
            }
        return [who, how, count > 1 ? tr("%lld times", count: count) : nil, Self.text(lastTime)].compactMap { $0 }.joined(separator: " · ")
    }
    private static func text(_ seconds: Int64) -> String {
        Date(timeIntervalSince1970: Double(seconds)).formatted(date: .abbreviated, time: .shortened)
    }
}
