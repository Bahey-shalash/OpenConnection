import Foundation

/// What a click on a notification opens. It travels inside the notification, so it also works after the app was quit.
public enum NotificationTarget: Equatable, Sendable {
    /// The question with this ID, or the one in front. Once it is answered, what was decided about the app at `app` shows instead.
    case question(UUID? = nil, app: String? = nil)
    /// An app on the Apps page, by its program path.
    case app(path: String)
    /// The History page, searched for a name; empty for all of it.
    case history(search: String = "")
    case onlineLists
    case profiles

    private static let kindKey = "open", valueKey = "value", appKey = "app"

    var userInfo: [String: String] {
        switch self {
        case .question(let id, let app):
            var info = [Self.kindKey: "question"]
            info[Self.valueKey] = id?.uuidString
            info[Self.appKey] = app
            return info
        case .app(let path): return [Self.kindKey: "app", Self.appKey: path]
        case .history(let search): return [Self.kindKey: "history", Self.valueKey: search]
        case .onlineLists: return [Self.kindKey: "lists"]
        case .profiles: return [Self.kindKey: "profiles"]
        }
    }

    init?(userInfo: [AnyHashable: Any]) {
        func text(_ key: String) -> String? { userInfo[key] as? String }
        switch text(Self.kindKey) {
        case "question": self = .question(text(Self.valueKey).flatMap(UUID.init(uuidString:)), app: text(Self.appKey))
        case "app":
            guard let path = text(Self.appKey) else { return nil }
            self = .app(path: path)
        case "history": self = .history(search: text(Self.valueKey) ?? "")
        case "lists": self = .onlineLists
        case "profiles": self = .profiles
        default: return nil
        }
    }

    /// The place of a notification about this, where later ones about the same thing take over; nil to leave that to the kind.
    var slot: NotificationSlot? {
        switch self {
        case .question(let id?, let app): NotificationSlot(identifier: "question-\(id.uuidString)", thread: app ?? "questions")
        case .app(let path): NotificationSlot(identifier: path, thread: path)
        case .question, .history, .onlineLists, .profiles: nil
        }
    }
}

extension NotificationKind {
    /// Where a click goes when the sender says nothing else.
    var target: NotificationTarget {
        switch self {
        case .connectionAlert: .question()
        case .alertTimeout, .ruleNotification: .history()
        case .subscription: .onlineLists
        case .profileSwitch: .profiles
        }
    }
    /// The identifier and thread of a notification. With neither a slot nor a target that has one, the next of this kind replaces it.
    func place(slot: NotificationSlot?, target: NotificationTarget?) -> NotificationSlot {
        let own = slot ?? target?.slot
        return NotificationSlot(
            identifier: own.map { "\(rawValue)-\($0.identifier)" } ?? rawValue, thread: "\(rawValue)-\(own?.thread ?? "")")
    }
}
