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
        guard case .object(var members) = defaults else { return defaults }
        // The app's notes on its own lists, for a restore in the app.
        members["openconnection-lists"] = nil
        guard let carried = members.removeValue(forKey: appKey) else { return .object(members) }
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

    /// The rules noted as waiting for a look. The app keeps that beside the rules, at `rules.<id>.approved`.
    static func unapproved(in settings: JSONValue) -> Set<String> {
        guard case .object(let notes)? = settings.lookup("rules") else { return [] }
        return Set(notes.filter { $0.value.lookup("approved") == .bool(false) }.keys)
    }

    /// Brings those notes in line with the rules of a `.lsbackup`, which states it in each rule. False when nothing had to change.
    /// A settings object the app has not written holds no notes: the app could not read one that had them alone.
    static func noteApproval(of rules: [Rule], in settings: inout JSONValue, at date: Date) -> Bool {
        guard settings.lookup("settings") != nil else { return false }
        var notes: [String: JSONValue] = [:]
        if case .object(let held)? = settings.lookup("rules") { notes = held }
        let before = notes
        let now = JSONValue.string(date.formatted(.iso8601))
        for rule in rules {
            let waits = rule.isApproved == false
            guard waits || notes[rule.id] != nil else { continue }
            var note = notes[rule.id] ?? .object(["created": now, "modified": now])
            note.set("approved", to: .bool(!waits))
            notes[rule.id] = note
        }
        guard notes != before else { return false }
        settings.set("rules", to: .object(notes))
        return true
    }

    /// Marks the rules the app has noted as waiting for a look, for a file that states it in the rule.
    static func markUnapproved(in configuration: inout Configuration, settings: Data) throws {
        guard !settings.isEmpty else { return }
        let waiting = unapproved(in: try JSONValue.parse(settings))
        configuration.policy.rules = configuration.policy.rules.mapIndividual { rule in
            var rule = rule
            if waiting.contains(rule.id) { rule.isApproved = false }
            return rule
        }
    }

    /// The settings object a restore writes, from the file's settings and those in force. nil when there is nothing the app could read.
    static func toRestore(_ file: JSONValue, merged: Bool, terminalStaysOn: Bool, service: any ServiceAPI) async throws -> JSONValue? {
        var restored = file
        let live = try await service.settings().data
        let current = live.isEmpty ? JSONValue.object([:]) : try JSONValue.parse(live)
        if merged { restored = members(of: restored, over: current) }
        do { try PreferenceKinds.check(all: restored) } catch {
            throw CLIError.failure("the app could not read the settings of this file: \(error) (--no-settings restores the rest)")
        }
        if merged, case .object(let incoming) = restored, case .object(let base) = current {
            restored = .object(base.merging(incoming) { _, new in new })
        }
        keepProgramAccess(of: current, in: &restored, terminalStaysOn: terminalStaysOn)
        keepWhatTheAppAloneChanges(of: current, in: &restored)
        // The app cannot read a settings object without its `settings`: other programs' keys do not make one on a service that has none.
        return !merged || restored.lookup("settings") != nil ? restored : nil
    }

    /// `settings`, or the settings in force, with the notes of the restored rules: which wait for a look, as each rule of the file says.
    static func approvalNoted(
        _ configuration: Configuration, over settings: JSONValue?, service: any ServiceAPI, at date: Date
    ) async throws -> JSONValue? {
        var target = settings
        if target == nil {
            let live = try await service.settings().data
            target = live.isEmpty ? nil : try JSONValue.parse(live)
        }
        guard var noted = target else { return settings }
        let rules = configuration.policy.rules.individual
        // A file can carry notes for rules it does not have, and an import gives rules without our keys new identifiers.
        keepNotes(on: Set(rules.map(\.id)), in: &noted)
        _ = noteApproval(of: rules, in: &noted, at: date)
        fitNotes(in: &noted)
        return noted != target ? noted : settings
    }

    private static func keepNotes(on ids: Set<String>, in settings: inout JSONValue) {
        guard case .object(let notes)? = settings.lookup("rules") else { return }
        settings.set("rules", to: .object(notes.filter { ids.contains($0.key) }))
    }

    /// Drops notes until the service takes the object, in the app's order (`SettingsEnvelope.encoded(within:)`): what waits for a look stays
    /// longest, then what changed last. The rules are restored before the settings, so a refusal here would leave half a restore.
    private static func fitNotes(in settings: inout JSONValue) {
        let limit = ConfigurationWire.maximumSettingsBytes - 16 * 1024
        guard settings.encoded().count > limit, case .object(let notes)? = settings.lookup("rules") else { return }
        func rank(_ note: (key: String, value: JSONValue)) -> (Int, String, String) {
            var changed = ""
            if case .string(let text)? = note.value.lookup("modified") { changed = text }
            return (note.value.lookup("approved") == .bool(false) ? 1 : 0, changed, note.key)
        }
        let order = notes.sorted { rank($0) > rank($1) }
        var (fits, tooMany) = (0, order.count)
        while tooMany - fits > 1 {
            let count = (fits + tooMany) / 2
            settings.set("rules", to: .object(Dictionary(uniqueKeysWithValues: order.prefix(count).map { ($0.key, $0.value) })))
            if settings.encoded().count > limit { tooMany = count } else { fits = count }
        }
        settings.set("rules", to: .object(Dictionary(uniqueKeysWithValues: order.prefix(fits).map { ($0.key, $0.value) })))
    }

    /// What programs may do is given in the app, so a file cannot widen it and the service would refuse the settings that try. The current
    /// permissions stay; a switch stays on when the file has it on too, or, for the terminal, when asked for.
    private static func keepProgramAccess(of current: JSONValue, in restored: inout JSONValue, terminalStaysOn: Bool) {
        let security = "settings.security."
        for key in ["programAccess", "programAccessUntil", "allowProgramAnswers"] { restored.set(security + key, to: current.lookup(security + key)) }
        // What the DNS proxy runs with is written by this Mac from the DNS settings. A file's text would replace it where no page shows it.
        restored.set("settings.dnsProxy", to: current.lookup("settings.dnsProxy"))
        let now = ServiceSettings(json: current.encoded())
        let file = ServiceSettings(json: restored.encoded())
        func setSwitch(_ name: String, flat: String, _ on: Bool) {
            for key in [flat, security + name] where restored.lookup(key) != nil { restored.set(key, to: .bool(on)) }
            if on { restored.set(security + name, to: .bool(true)) }
        }
        setSwitch("allowTerminalAccess", flat: "allowCommandLineAccess", now.allowTerminalAccess && (file.allowTerminalAccess || terminalStaysOn))
        setSwitch("allowGUIScripting", flat: "allowGUIScripting", now.allowGUIScripting && file.allowGUIScripting)
    }
}
