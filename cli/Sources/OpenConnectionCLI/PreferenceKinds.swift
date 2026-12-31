import Foundation

/// What a preference may hold. The app reads a setting only in its own kind: with another one it cannot read the settings at all, and the
/// service ignores the value.
enum PreferenceKind: String {
    case trueOrFalse = "true or false"
    case number = "a number"
    case wholeNumber = "a whole number"
    case text
    case date = "a date and time such as 2026-01-31T18:00:00Z"
    case list = "a list"
    case group = "a group of settings"

    /// The kind of a value as it is written; nil for null, which stands for the default.
    init?(of value: JSONValue) {
        switch value {
        case .null: return nil
        case .bool: self = .trueOrFalse
        case .number: self = .number
        case .string: self = .text
        case .array: self = .list
        case .object: self = .group
        }
    }

    func accepts(_ value: JSONValue) -> Bool {
        switch (self, value) {
        case (_, .null): true
        case (.wholeNumber, .number(let number)): number == number.rounded()
        case (.date, .string(let text)): (try? Date(text, strategy: .iso8601)) != nil
        default: self == PreferenceKind(of: value)
        }
    }
}

/// The settings the app has, by its own type (`AppSettings` and `DNSSettings`), so that a value that is wrong in the store can be corrected
/// and a wrong one is refused where nothing is stored yet. A key that is missing here is judged by the value it has.
enum PreferenceKinds {
    static let known: [String: PreferenceKind] = {
        var kinds: [String: PreferenceKind] = ["settings": .group, "settings.dnsProxy": .text]
        for (group, keys) in groups {
            kinds["settings.\(group)"] = .group
            for (kind, names) in keys { for name in names.split(separator: " ") { kinds["settings.\(group).\(name)"] = kind } }
        }
        return kinds
    }()

    /// Throws when `new`, written to `key`, puts a value of the wrong kind there or, for a group, anywhere below it.
    static func check(_ new: JSONValue, for key: String, in settings: JSONValue) throws {
        guard let kind = known[key] else {
            guard let held = settings.lookup(key).flatMap(PreferenceKind.init(of:)), !held.accepts(new) else { return }
            throw refusal(of: new, for: key, taking: held, hint: " (write-preference --remove \(key) clears what is stored)")
        }
        guard kind.accepts(new) else { throw refusal(of: new, for: key, taking: kind) }
        for (path, kind) in known.sorted(by: { $0.key < $1.key }) where path.hasPrefix(key + ".") {
            guard let part = new.lookup(String(path.dropFirst(key.count + 1))), !kind.accepts(part) else { continue }
            throw refusal(of: part, for: path, taking: kind)
        }
    }

    private static func refusal(of value: JSONValue, for key: String, taking kind: PreferenceKind, hint: String = "") -> CLIError {
        let given = PreferenceKind(of: value)
        let instead = given == nil || given == kind || (kind, given) == (.wholeNumber, .number) || (kind, given) == (.date, .text)
        let but = instead ? "" : ", not \(given?.rawValue ?? "")"
        return .failure("\(key) takes \(kind.rawValue)\(but); nothing changed\(hint)")
    }

    private static let groups: [String: [PreferenceKind: String]] = [
        "general": [
            .trueOrFalse: "filterEnabled showMenuBarExtra welcomeShown builtInBlocklistsInstalled adListWanted allowApplePrograms blockAllTraffic",
            .date: "filterResumesAt", .text: "filterFailMode filterDamagedStateDefault"
        ],
        "controlCenter": [
            .trueOrFalse: "numericRates flashOnBlocked inactivityWarning silentModeSymbol clickSwitchesProtection", .text: "rateUnit menuBarStyle"
        ],
        "alert": [
            .trueOrFalse: "confirmWithReturnAndEscape timeoutEnabled alwaysShowPortDetails restrictToActiveProfile preferPathBasedRules",
            .wholeNumber: "timeoutSeconds defaultLifetimeTag", .text: "timeoutAction defaultLifetime defaultScope portDetail"
        ],
        "monitor": [
            .trueOrFalse: "includeLocalNetwork floatOnTop showLog recordDestinations recordHistory", .wholeNumber: "refreshSeconds",
            .text: "hierarchy range sort userScope", .list: "additionalLocalRanges", .group: "myLocation"
        ],
        "profiles": [.trueOrFalse: "automaticSwitching", .text: "unknownNetwork unknownNetworkProfileID", .list: "rememberedNetworks"],
        "security": [
            .trueOrFalse: "allowTerminalAccess allowGUIScripting allowProgramAnswers allowGlobalRuleEditing allowProfileSwitching allowRuleEditing "
                + "allowSettingsEditing hideConnectionsFromOtherUsers filterVerification",
            .wholeNumber: "programAccessUntil", .list: "programAccess"
        ],
        "dns": [
            .trueOrFalse: "enabled testDomainIsCustom dnsBlocking", .text: "testDomain", .list: "exceptions disabledInProfiles",
            .group: "primary secondary profileResolvers"
        ],
        "notifications": [
            .trueOrFalse: "profileSwitching alertTimeout listFailures enableShowNotificationRules enablePlaySoundRules", .text: "soundName"
        ],
        "update": [.trueOrFalse: "automaticChecks", .text: "channel lastResult", .date: "lastChecked", .number: "interval"],
        "advanced": [.trueOrFalse: "approveRulesAutomatically markNewRulesUnapproved markNewBlocklistEntriesUnapproved"],
        "hotKeys": [.group: "controlCenter monitor"]
    ]
}
