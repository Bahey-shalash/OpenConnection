import Foundation
import PolicyCore
import PolicyWire

/// `mode`, `pause` and `resume`: what happens to a connection no rule decides about, and protection switched off for a while.
enum ProtectionCommands {
    private static let modes: [(word: String, mode: OperationMode)] = [("ask", .interactive), ("allow", .silentAllow), ("deny", .silentDeny)]

    static let modeSpec = CommandSpec(
        "mode", summary: "Show or set what happens when no rule matches: ask, allow or deny.",
        positionals: [PositionalSpec("ask|allow|deny")],
        notes: [
            "While a profile is active, its mode is the one in force, and that is what changes.",
            "Needs an administrator and the permission to change settings; 'allow' also the one to reduce the protection "
                + "(see: openconnection restrictions)."
        ])
    static func mode(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        var wanted: OperationMode?
        if let word = args.positionals.first {
            guard let found = modes.first(where: { $0.word == word }) else { throw CLIError.usage("give ask, allow or deny") }
            wanted = found.mode
        }
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: false)
        guard let wanted else { return ctx.out(word(snapshot.effectiveMode)) }
        var operation = ConfigurationOperation.setOperationMode(wanted)
        var place = ""
        if var profile = snapshot.configuration.profiles.first(where: { $0.id == snapshot.activeProfileID }) {
            profile.mode = wanted
            operation = .upsertProfile(profile)
            place = " in profile \(profile.name)"
        }
        _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: snapshot.revision, operations: [operation]))
        ctx.out("Now \(word(wanted))\(place) when no rule matches.")
    }
    private static func word(_ mode: OperationMode) -> String { modes.first { $0.mode == mode }?.word ?? mode.rawValue }

    static let pauseSpec = CommandSpec(
        "pause", summary: "Switch protection off for a while.",
        options: [OptionSpec(nil, "until-resumed", help: "Stay off until 'resume', with no end of its own.")],
        positionals: [PositionalSpec("time")],
        notes: [
            "The time is like 15m, 1h or 1d; without one it is 15 minutes, and the service switches protection on again by itself.",
            "Block All is switched off too, or this Mac would stay offline with its protection off.",
            "Needs an administrator and the permissions to change settings and to reduce the protection (see: openconnection restrictions)."
        ])
    static let resumeSpec = CommandSpec(
        "resume", summary: "Switch protection on again.",
        notes: ["Needs an administrator and the permission to change settings (see: openconnection restrictions)."])

    static func pause(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let forGood = args.flag("until-resumed")
        if forGood && !args.positionals.isEmpty { throw CLIError.usage("a time and --until-resumed exclude each other") }
        let end = forGood ? nil : ctx.env.now().addingTimeInterval(try Format.parseDuration(args.positionals.first ?? "15m"))
        try await write(ctx) { settings in
            settings.set("settings.general.filterEnabled", to: .bool(false))
            settings.set("settings.general.blockAllTraffic", to: .bool(false))
            settings.set("settings.general.filterResumesAt", to: end.map { .string($0.formatted(.iso8601)) })
        }
        let until = end.map { "until \(Format.timestamp($0, zone: ctx.env.timeZone))" } ?? "until you run 'openconnection resume'"
        ctx.out("Protection is off \(until).")
    }

    static func resume(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        try await write(ctx) { settings in
            settings.set("settings.general.filterEnabled", to: .bool(true))
            settings.set("settings.general.filterResumesAt", to: nil)
        }
        ctx.out("Protection is on.")
    }

    private static func write(_ ctx: CommandContext, _ edit: (inout JSONValue) -> Void) async throws {
        var (settings, revision) = try await SettingsCommands.load(ctx)
        edit(&settings)
        _ = try await ctx.service().updateSettings(SettingsChange(expectedRevision: revision, data: settings.encoded()))
    }
}
