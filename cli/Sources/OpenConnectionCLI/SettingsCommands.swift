import Foundation
import PolicyCore
import PolicyWire

enum SettingsCommands {
    /// Loads the service's settings object and its revision. No stored settings reads as an empty object.
    static func load(_ ctx: CommandContext) async throws -> (value: JSONValue, revision: UInt64) {
        let snapshot = try await ctx.service().settings()
        if snapshot.data.isEmpty { return (.object([:]), snapshot.revision) }
        let value = try JSONValue.parse(snapshot.data)
        guard case .object = value else { throw CLIError.failure("the service settings are not a JSON object") }
        return (value, snapshot.revision)
    }

    static let listSpec = CommandSpec(
        "list-preferences", summary: "List all preferences (the service's settings) as key = value lines.",
        options: [
            OptionSpec("g", "global-only", help: "Only preferences affecting all users."),
            OptionSpec("u", "user-only", help: "Only preferences affecting the current user."),
            OptionSpec("j", "json", help: "Print the settings object as JSON.")
        ],
        notes: [
            "The service keeps one settings object for the machine, so every preference is global: --user-only lists nothing.",
            "Nested keys are shown as dotted paths, for example settings.security.allowTerminalAccess."
        ])
    static func list(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let (value, _) = try await load(ctx)
        if args.flag("global-only") && args.flag("user-only") { throw CLIError.usage("--global-only and --user-only exclude each other") }
        if args.flag("user-only") {
            ctx.err("No per-user preferences: the service stores one machine-wide settings object.")
            return
        }
        if args.flag("json") {
            ctx.raw(String(decoding: value.encoded(pretty: true), as: UTF8.self))
            return
        }
        for (key, leaf) in value.flattened() { ctx.out("\(key) = \(leaf.compact)") }
    }

    static let readSpec = CommandSpec(
        "read-preference", summary: "Read one or more preference values.",
        options: [OptionSpec("j", "json", help: "Print values as JSON (strings quoted).")],
        positionals: [PositionalSpec("preference key", required: true, variadic: true)],
        notes: [
            "One key prints just its value; several keys print key = value lines. A missing key is an error (exit 1).",
            "Without --json a tab, a line break or another control character in a value is shown as ?; --json gives the value as it is stored."
        ])
    static func read(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let (value, _) = try await load(ctx)
        var missing: [String] = []
        for key in args.positionals {
            guard let found = value.lookup(key) else {
                missing.append(key)
                continue
            }
            let text = args.flag("json") ? String(decoding: found.encoded(), as: UTF8.self) : found.compact
            let shown = args.positionals.count == 1 ? text : "\(key) = \(text)"
            args.flag("json") ? ctx.raw(shown) : ctx.out(shown)
        }
        if !missing.isEmpty { throw CLIError.failure("no value for: " + missing.joined(separator: ", ")) }
    }

    static let writeSpec = CommandSpec(
        "write-preference", summary: "Write (or remove) a preference value.",
        options: [
            OptionSpec("r", "remove", help: "Remove the value for the key."),
            OptionSpec("s", "string", help: "Store the value as a string even if it reads as JSON (true, 12, ...).")
        ],
        positionals: [PositionalSpec("key", required: true), PositionalSpec("new value")],
        notes: [
            "Values that parse as JSON (true, 5, [\"a\"], {\"b\":1}) are stored as such; anything else is a string.",
            "settings.dnsProxy is always stored as text, because its value is a JSON document kept in a string.",
            "A key that has a value takes only another of the same kind (true or false, a number, text, a list, a group), or null for the default.",
            "The change is checked against the settings revision read just before: if another writer saved in between, nothing changes.",
            "Needs the permission to change settings (see: openconnection restrictions). What programs may do is changed in the app only: here it "
                + "can be reduced, never widened."
        ])
    /// Settings whose value is a string that happens to hold JSON. The app and the service decode a string there, so an object in its place
    /// makes the whole settings document unreadable to the app and the setting absent for the service.
    private static let textKeys: Set<String> = ["settings.dnsProxy"]
    static func write(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let key = args.positionals[0]
        guard !key.isEmpty else { throw CLIError.usage("empty key") }
        if args.flag("remove") {
            guard args.positionals.count == 1 else { throw CLIError.usage("--remove takes no value") }
        } else if args.positionals.count != 2 {
            throw CLIError.usage("missing <new value> (use --remove to delete a key)")
        }
        var (value, revision) = try await load(ctx)
        if args.flag("remove") {
            guard value.lookup(key) != nil else { throw CLIError.failure("no value for \(key)") }
            // Remove at the exact top-level key if present, else at the dotted path.
            value.set(key, to: nil)
        } else {
            try refuseBelowValue(key, in: value)
            let isText = args.flag("string") || textKeys.contains(key)
            let new = JSONValue.fromCommandLine(args.positionals[1], forceString: isText)
            try refuseAnotherKind(new, for: key, in: value)
            value.set(key, to: new)
        }
        let data = value.encoded()
        // The client would refuse it as an "invalid request", which says nothing about the size.
        guard data.count <= ConfigurationWire.maximumSettingsBytes else {
            throw CLIError.failure(
                "the settings would be \(data.count) bytes and the service takes \(ConfigurationWire.maximumSettingsBytes) at most; nothing changed")
        }
        let revisions = try await ctx.service().updateSettings(SettingsChange(expectedRevision: revision, data: data))
        if args.flag("remove") {
            ctx.out("Removed \(key) (settings revision \(revisions.settingsRevision))")
        } else {
            ctx.out("\(key) = \(value.lookup(key)?.compact ?? "") (settings revision \(revisions.settingsRevision))")
        }
    }

    /// The settings that are counted: a fraction there is as unreadable as a word. Other numbers may be stored without one and take one.
    private static let wholeNumberKeys: Set<String> = ["settings.alert.timeoutSeconds", "settings.monitor.refreshSeconds"]
    /// The app reads a setting only in its own kind. With another one it cannot read the settings at all, and the service ignores the value,
    /// so what is stored says which kind a key takes. null stands for the default.
    private static func refuseAnotherKind(_ new: JSONValue, for key: String, in settings: JSONValue) throws {
        func kind(_ value: JSONValue) -> String? {
            switch value {
            case .null: nil
            case .bool: "true or false"
            case .number: "a number"
            case .string: "text"
            case .array: "a list"
            case .object: "a group of settings"
            }
        }
        guard let held = settings.lookup(key).flatMap(kind), let given = kind(new) else { return }
        if held != given { throw CLIError.failure("\(key) takes \(held), not \(given); nothing changed") }
        if wholeNumberKeys.contains(key), case .number(let number) = new, number != number.rounded() {
            throw CLIError.failure("\(key) takes a whole number; nothing changed")
        }
    }

    /// Writing below a value that is not a group of settings would replace it, and everything it holds, with a new group.
    private static func refuseBelowValue(_ key: String, in settings: JSONValue) throws {
        guard case .object(var group) = settings, group[key] == nil else { return }
        let parts = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        for (index, part) in parts.dropLast().enumerated() {
            guard let next = group[part] else { return }
            guard case .object(let inner) = next else {
                let path = parts.prefix(index + 1).joined(separator: ".")
                throw CLIError.failure("\(path) is a single value, not a group of settings; write \(path) itself")
            }
            group = inner
        }
    }

    static let restrictionsSpec = CommandSpec(
        "restrictions", summary: "Show what this caller may do with the service.",
        options: [OptionSpec("j", "json", help: "Output JSON.")],
        notes: [
            "The state, the rules, the settings, 'explain' and 'propose-rule' are open. The history and every change need a permission that is "
                + "given in the app, under Settings > Security, and that ends by itself. The service checks it; this command only reports what "
                + "the service's settings and authorization table say.",
            "Alerts are answered in the app. No permission lets another program answer one."
        ])
    struct Report: Codable {
        var userID: UInt32
        var session: String
        var clientOrigin: String
        /// Whether the service counts this user as a configuration writer; nil when the service does not say.
        var isWriter: Bool?
        var allowTerminalAccess: Bool
        var allowGUIScripting: Bool
        var allowGlobalRuleEditing: Bool
        var allowProfileSwitching: Bool
        var hideConnectionsFromOtherUsers: Bool
        /// What this client is permitted now (`ProgramAccess`), and when that ends, in seconds since 1970.
        var permissions: [String]
        var permissionsUntil: Int64?
        var notes: [String]
    }
    /// What the service's authorization table (`ServiceAuthorization`, `AgentOperation.authority`) says for these settings and this
    /// client, read from the table rather than a copy of its rules (SRP-CLI-05).
    static func restrictionNotes(_ s: ServiceSettings, origin: ClientOrigin, permitted: Set<ProgramAccess>, isWriter: Bool?) -> [String] {
        var notes: [String] = []
        if permitted.isEmpty {
            notes.append("Nothing is permitted to this client now: the service refuses the history and every change.")
        } else if permitted.count < ProgramAccess.allCases.count {
            let missing = ProgramAccess.allCases.filter { !permitted.contains($0) }.map(\.title)
            notes.append("Not permitted to this client: \(missing.joined(separator: ", ")).")
        }
        let globalEditing = AuthorityPermission.globalRuleEditing.isGranted(by: s)
        notes.append(
            globalEditing
                ? "Standard users may edit global rules, groups, online lists and imports."
                : "Global rules, groups, online lists and whole-model restores need an administrator (a configuration writer).")
        let writerOnly = [
            (ConfigurationOperation.setOperationMode(.interactive).requirement, "mode"),
            (ConfigurationOperation.deleteProfile(id: "").requirement, "profile definitions"),
            (AgentOperation.updateSettings.authority.requirement, "settings changes")
        ].filter { $0.0 == .writer }.map(\.1)
        if !writerOnly.isEmpty { notes.append("Always administrator-only: \(writerOnly.joined(separator: ", ")).") }
        if case .writerOr(let permission) = AgentOperation.setActiveProfile.authority.requirement, !permission.isGranted(by: s) {
            notes.append("Switching the active profile needs an administrator while profile switching is off.")
        }
        let standing =
            switch isWriter {
            case true?: "The service counts this user as one."
            case false?: "The service does not count this user as one: its writes are limited to its own rules and what the Allow settings open."
            case nil: "This service does not say whether this user is one; a refused write answers 'not authorised'."
            }
        notes.append(
            "Administrators are the users in the daemon settings' configurationWriterUserIDs or, without that list, the members of the "
                + "'\(ServiceAuthorization.administratorGroup)' group. " + standing)
        return notes
    }
    static func restrictions(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let snapshot = try await service.settings()
        let s = snapshot.data.isEmpty ? ServiceSettings() : ServiceSettings(json: snapshot.data)
        let origin = ctx.env.clientOrigin()
        let permitted = s.programAccess(of: origin, at: ctx.env.now())
        let notes = restrictionNotes(s, origin: origin, permitted: permitted, isWriter: snapshot.callerIsWriter)
        let report = Report(
            userID: service.principal.userID, session: service.principal.sessionID, clientOrigin: origin.rawValue, isWriter: snapshot.callerIsWriter,
            allowTerminalAccess: s.allowTerminalAccess, allowGUIScripting: s.allowGUIScripting, allowGlobalRuleEditing: s.allowGlobalRuleEditing,
            allowProfileSwitching: s.allowProfileSwitching, hideConnectionsFromOtherUsers: s.hideConnectionsFromOtherUsers,
            permissions: ProgramAccess.allCases.filter(permitted.contains).map(\.rawValue),
            permissionsUntil: origin == .direct || permitted.isEmpty ? nil : s.programAccessUntil, notes: notes)
        if args.flag("json") {
            ctx.raw(try Format.json(report))
            return
        }
        let rights =
            switch report.isWriter {
            case true?: "all"
            case false?: "own rules only, plus what the Allow settings open"
            case nil: "not reported by the service"
            }
        let titles = ProgramAccess.allCases.filter(permitted.contains).map(\.title).joined(separator: ", ")
        let until = report.permissionsUntil.map { " (until \(Format.timestamp(unix: $0, zone: ctx.env.timeZone)))" } ?? ""
        // Laid out here; the two words from the service are cleaned where they are put in.
        ctx.raw(
            """
            User:                          \(report.userID) (\(Format.printable(report.session)))
            Client started from:           \(origin == .direct
                ? "the app" : origin == .terminal ? "the command line" : "a scripting host")
            Permitted to this client:      \(titles.isEmpty ? "nothing" : titles + until)
            Configuration writer:          \(report.isWriter.map { $0 ? "yes" : "no" } ?? "not reported by the service")
            Rights of this user:           \(rights)
            Allow terminal access:         \(s.allowTerminalAccess ? "on" : "off")
            Allow GUI scripting:           \(s.allowGUIScripting ? "on" : "off")
            Allow global rule editing:     \(s.allowGlobalRuleEditing ? "on" : "off")
            Allow profile switching:       \(s.allowProfileSwitching ? "on" : "off")
            Hide connections from others:  \(s.hideConnectionsFromOtherUsers ? "on" : "off")
            """)
        for n in notes { ctx.out("- " + n) }
    }
}

extension ProgramAccess {
    var title: String {
        switch self {
        case .readHistory: "read the history"
        case .changeRules: "change rules"
        case .changeSettings: "change settings"
        case .reduceProtection: "reduce the protection"
        }
    }
}
