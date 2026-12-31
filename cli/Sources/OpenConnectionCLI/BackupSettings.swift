import Foundation
import PolicyCore
import PolicyWire

/// The settings inside a `.lsbackup`. The app carries them under one key of `globalDefaults`, encoded by a plain `JSONEncoder`, so a date
/// is a number of seconds since 2001. The service stores them as the `settings` member of its settings object, with dates written out.
enum BackupSettings {
    static let appKey = "openconnection-settings"
    private static let dates = ["general.filterResumesAt", "update.lastChecked"]
    /// What a file from the app does not set: the protection switches (as a restore in the app keeps them until the person agrees on its
    /// review page) and the date of the last update check.
    private static let kept = [
        "general.filterEnabled", "general.filterResumesAt", "general.blockAllTraffic", "general.allowApplePrograms", "general.filterFailMode",
        "general.filterDamagedStateDefault", "dns.dnsBlocking", "alert.timeoutEnabled", "alert.timeoutAction", "monitor.recordHistory", "security",
        "update.lastChecked"
    ]

    /// The copy of the service's settings that goes under the app's key.
    static func forApp(_ settings: JSONValue) -> JSONValue {
        var copy = settings
        for key in dates {
            guard case .string(let text)? = copy.lookup(key) else { continue }
            let date = try? Date(text, strategy: .iso8601)
            copy.set(key, to: date.map { .number($0.timeIntervalSinceReferenceDate) })
        }
        return copy
    }

    /// The `globalDefaults` of a file as members of a settings object: the app's key becomes `settings`, with what the file may not set
    /// taken from `current`. A file that has `settings` itself was made here and needs no such copy.
    static func members(of defaults: JSONValue, over current: JSONValue) -> JSONValue {
        guard case .object(var members) = defaults, let carried = members.removeValue(forKey: appKey) else { return defaults }
        guard members["settings"] == nil, case .object = carried else { return .object(members) }
        var settings = carried
        for key in kept { settings.set(key, to: current.lookup("settings." + key)) }
        members["settings"] = settings
        return .object(members)
    }

    /// The service refuses all settings when a program brings other suggestions, shows people each other's connections, or has questions allowed
    /// that nobody answers. These stay as they are here: suggestions come and go every day, so an older file nearly always has others.
    static func keepWhatTheAppAloneChanges(of current: JSONValue, in restored: inout JSONValue) {
        restored.set("expiredRules", to: current.lookup("expiredRules"))
        let now = ServiceSettings(json: current.encoded())
        let proposed = ServiceSettings(json: restored.encoded())
        if proposed.showsOtherUsers(beyond: now) { restored.set("settings.security.hideConnectionsFromOtherUsers", to: .bool(true)) }
        guard proposed.answersMoreQuestions(than: now) else { return }
        // Switched on here already, not a word of the section may change.
        let kept = now.automaticAllow == nil ? ["alert.timeoutEnabled", "alert.timeoutAction"] : ["alert"]
        for key in kept { restored.set("settings." + key, to: current.lookup("settings." + key)) }
    }
}
