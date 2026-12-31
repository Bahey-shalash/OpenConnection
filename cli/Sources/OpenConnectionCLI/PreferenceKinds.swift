import Foundation

/// What a preference may hold. The app reads a setting only in its own kind: with another one it cannot read the settings at all, and the
/// service ignores the value.
enum PreferenceKind: String {
    case trueOrFalse = "true or false"
    case number = "a number"
    case wholeNumber = "a whole number"
    case port = "a port number (0 to 65535)"
    case keyCode = "a whole number from 0 to 4294967295"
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
        // Past this a number read as JSON is no longer exact, and further on the app cannot hold it.
        case (.wholeNumber, .number(let number)): number == number.rounded() && abs(number) <= 0x1p53
        case (.port, .number(let number)): UInt16(exactly: number) != nil
        case (.keyCode, .number(let number)): UInt32(exactly: number) != nil
        case (.date, .string(let text)): (try? Date(text, strategy: .iso8601)) != nil
        default: self == PreferenceKind(of: value)
        }
    }
}

/// The settings the app has, by its own type (`AppSettings` and `DNSSettings`), so that a value that is wrong in the store can be corrected
/// and a wrong one is refused where nothing is stored yet. A key that is missing here is judged by the value it has. `*` stands for each entry of
/// a list or of a group whose keys are the person's own. The app's tests read the same table from `Tests/Golden/PreferenceKinds`.
enum PreferenceKinds {
    static let known: [String: PreferenceKind] = {
        var kinds: [String: PreferenceKind] = ["settings": .group, "settings.dnsProxy": .text]
        for group in groups.keys { kinds["settings.\(group)"] = .group }
        for (group, keys) in groups {
            for (kind, names) in keys { for name in names.split(separator: " ") { kinds["settings.\(group).\(name)"] = kind } }
        }
        return kinds
    }()
    /// What the app cannot do without: its group cannot be read when one of these is missing or null.
    static let required = Set(
        [
            "monitor.myLocation": "latitude longitude name", "dns.exceptions.*": "id domain plainServer", "dns.profileResolvers.*": "primary",
            "hotKeys.controlCenter": "keyCode modifiers", "hotKeys.monitor": "keyCode modifiers"
        ].flatMap { group, names in names.split(separator: " ").map { "settings.\(group).\($0)" } } + ["settings"])

    /// Throws when `new`, written to `key`, puts a value of the wrong kind there or anywhere below it, or leaves a group without a part the app
    /// needs. One that was incomplete before may be completed step by step.
    static func check(_ new: JSONValue, for key: String, in settings: JSONValue) throws {
        guard let kind = known[pattern(of: key)] else {
            guard let held = settings.lookup(key).flatMap(PreferenceKind.init(of:)), !held.accepts(new) else { return }
            throw refusal(of: new, for: key, taking: held, hint: " (write-preference --remove \(key) clears what is stored)")
        }
        guard kind.accepts(new) else { throw refusal(of: new, for: key, taking: kind) }
        try checkAll(new, at: key, pattern: pattern(of: key))
        try checkGroups(of: key, in: settings, after: new)
    }
    /// The same for the removal of `key`.
    static func checkRemoval(of key: String, in settings: JSONValue) throws { try checkGroups(of: key, in: settings, after: nil) }
    /// The same for the settings of a file, all at once.
    static func check(all settings: JSONValue) throws {
        if let settings = settings.lookup("settings") { try checkAll(settings, at: "settings", pattern: "settings") }
    }

    private static func checkAll(_ value: JSONValue, at key: String, pattern: String) throws {
        guard let kind = known[pattern] else { return }
        let isNeeded = required.contains(pattern) || pattern.hasSuffix(".*")
        guard kind.accepts(value), value != .null || !isNeeded else { throw refusal(of: value, for: key, taking: kind) }
        switch value {
        case .object(let members):
            if let missing = missing(from: members, of: pattern).first { throw incomplete(key, without: missing) }
            for (name, member) in members.sorted(by: { $0.key < $1.key }) {
                try checkAll(member, at: "\(key).\(name)", pattern: Self.pattern(of: name, in: pattern))
            }
        case .array(let entries):
            for (index, entry) in entries.enumerated() { try checkAll(entry, at: "\(key)[\(index)]", pattern: pattern + ".*") }
        default: return
        }
    }
    /// The groups around `key`, as `value` in its place (nil removes it) leaves them.
    private static func checkGroups(of key: String, in settings: JSONValue, after value: JSONValue?) throws {
        var changed = settings
        changed.set(key, to: value)
        var group = key
        while let dot = group.lastIndex(of: ".") {
            group = String(group[..<dot])
            guard case .object(let members)? = changed.lookup(group), let missing = missing(from: members, of: pattern(of: group)).first else { continue }
            if case .object(let before)? = settings.lookup(group), !Self.missing(from: before, of: pattern(of: group)).isEmpty { continue }
            throw incomplete(group, without: missing)
        }
    }
    private static func missing(from members: [String: JSONValue], of pattern: String) -> [String] {
        required.filter { $0.hasPrefix(pattern + ".") }.map { String($0.dropFirst(pattern.count + 1)) }.sorted()
            .filter { !$0.contains(".") && members[$0] == nil }
    }

    private static func pattern(of key: String) -> String {
        let parts = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        return parts.dropFirst().reduce(parts.first ?? key) { pattern(of: $1, in: $0) }
    }
    private static func pattern(of name: String, in group: String) -> String { known[group + ".*"] == nil ? "\(group).\(name)" : group + ".*" }

    private static func incomplete(_ group: String, without missing: String) -> CLIError {
        .failure("\(group) needs \(missing); write or remove \(group) as a whole; nothing changed")
    }
    private static func refusal(of value: JSONValue, for key: String, taking kind: PreferenceKind, hint: String = "") -> CLIError {
        let given = PreferenceKind(of: value)
        let instead = given == nil || given == kind || given == .number || (kind, given) == (.date, .text)
        let but = value == .null ? ", not null" : instead ? "" : ", not \(given?.rawValue ?? "")"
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
        "dns.primary": server, "dns.secondary": server, "dns.profileResolvers.*": [.group: "primary secondary"],
        "dns.profileResolvers.*.primary": server, "dns.profileResolvers.*.secondary": server,
        "dns.exceptions.*": [.text: "id domain plainServer profileID"], "dns.disabledInProfiles": [.text: "*"],
        "notifications": [
            .trueOrFalse: "profileSwitching alertTimeout listFailures enableShowNotificationRules enablePlaySoundRules", .text: "soundName"
        ],
        "update": [.trueOrFalse: "automaticChecks", .text: "channel lastResult", .date: "lastChecked", .number: "interval"],
        "advanced": [.trueOrFalse: "approveRulesAutomatically markNewRulesUnapproved markNewBlocklistEntriesUnapproved"],
        "hotKeys": [.group: "controlCenter monitor"], "hotKeys.controlCenter": hotKey, "hotKeys.monitor": hotKey,
        "monitor.myLocation": [.number: "latitude longitude", .text: "name"], "monitor.additionalLocalRanges": [.text: "*"],
        "security.programAccess": [.text: "*"]
    ]
    private static let server: [PreferenceKind: String] = [.text: "preset dnsProtocol host spkiBase64 url bootstrapAddress", .port: "port"]
    private static let hotKey: [PreferenceKind: String] = [.keyCode: "keyCode modifiers"]
}
