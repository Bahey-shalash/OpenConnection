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
            ctx.out(String(decoding: value.encoded(pretty: true), as: UTF8.self))
            return
        }
        for (key, leaf) in value.flattened() { ctx.out("\(key) = \(leaf.compact)") }
    }

    static let readSpec = CommandSpec(
        "read-preference", summary: "Read one or more preference values.",
        options: [OptionSpec("j", "json", help: "Print values as JSON (strings quoted).")],
        positionals: [PositionalSpec("preference key", required: true, variadic: true)],
        notes: ["One key prints just its value; several keys print key = value lines. A missing key is an error (exit 1)."])
    static func read(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let (value, _) = try await load(ctx)
        var missing: [String] = []
        for key in args.positionals {
            guard let found = value.lookup(key) else {
                missing.append(key)
                continue
            }
            let text = args.flag("json") ? String(decoding: found.encoded(), as: UTF8.self) : found.compact
            ctx.out(args.positionals.count == 1 ? text : "\(key) = \(text)")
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
            "The change is checked against the settings revision read just before: if another writer saved in between, nothing changes.",
            "Needs the service's write permission (see: openconnection restrictions)."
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
            let isText = args.flag("string") || textKeys.contains(key)
            value.set(key, to: JSONValue.fromCommandLine(args.positionals[1], forceString: isText))
        }
        let revisions = try await ctx.service().updateSettings(SettingsChange(expectedRevision: revision, data: value.encoded()))
        if args.flag("remove") {
            ctx.out("Removed \(key) (settings revision \(revisions.settingsRevision))")
        } else {
            ctx.out("\(key) = \(value.lookup(key)?.compact ?? "") (settings revision \(revisions.settingsRevision))")
        }
    }

    static let restrictionsSpec = CommandSpec(
        "restrictions", summary: "Show what this caller may do with the service.",
        options: [OptionSpec("j", "json", help: "Output JSON.")],
        notes: [
            "Reads are open to the pinned user. Writes are checked by the service against its settings and writers; this command reports the "
                + "settings it can read, whether the service counts this user as a writer, how this client would be classified and what the "
                + "service's authorization table says, but it never tries a write."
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
        var writesBlockedByOrigin: Bool
        var notes: [String]
    }
    /// What the service's authorization table (`ServiceAuthorization`, `AgentOperation.authority`) says for these settings and this
    /// client, read from the table rather than a copy of its rules (SRP-CLI-05).
    static func restrictionNotes(_ s: ServiceSettings, origin: ClientOrigin, blocked: Bool, isWriter: Bool?) -> [String] {
        var notes: [String] = []
        if blocked {
            notes.append(
                "This client runs under a \(origin == .terminal ? "terminal" : "scripting host") and the matching setting is off: the service "
                    + "refuses its writes."
            )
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
        let blocked = !ServiceAuthorization.originPermitted(origin, by: s)
        let notes = restrictionNotes(s, origin: origin, blocked: blocked, isWriter: snapshot.callerIsWriter)
        let report = Report(
            userID: service.principal.userID, session: service.principal.sessionID, clientOrigin: origin.rawValue, isWriter: snapshot.callerIsWriter,
            allowTerminalAccess: s.allowTerminalAccess, allowGUIScripting: s.allowGUIScripting, allowGlobalRuleEditing: s.allowGlobalRuleEditing,
            allowProfileSwitching: s.allowProfileSwitching, hideConnectionsFromOtherUsers: s.hideConnectionsFromOtherUsers,
            writesBlockedByOrigin: blocked, notes: notes)
        if args.flag("json") {
            ctx.out(try Format.json(report))
            return
        }
        let writing =
            switch (blocked, report.isWriter) {
            case (true, _): "refused by the service"
            case (false, true?): "allowed"
            case (false, false?): "own rules only, plus what the Allow settings open"
            case (false, nil): "allowed by settings (the writer list may still refuse)"
            }
        ctx.out(
            """
            User:                          \(report.userID) (\(report.session))
            Client started from:           \(origin == .direct
                ? "direct (no terminal or scripting parent found)" : origin == .terminal ? "a terminal" : "a scripting host")
            Reading:                       allowed
            Configuration writer:          \(report.isWriter.map { $0 ? "yes" : "no" } ?? "not reported by the service")
            Writing from this client:      \(writing)
            Allow terminal access:         \(s.allowTerminalAccess ? "on" : "off")
            Allow GUI scripting:           \(s.allowGUIScripting ? "on" : "off")
            Allow global rule editing:     \(s.allowGlobalRuleEditing ? "on" : "off")
            Allow profile switching:       \(s.allowProfileSwitching ? "on" : "off")
            Hide connections from others:  \(s.hideConnectionsFromOtherUsers ? "on" : "off")
            """)
        for n in notes { ctx.out("- " + n) }
    }
}
