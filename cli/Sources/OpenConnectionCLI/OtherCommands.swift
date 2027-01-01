import Foundation
import PolicyWire

enum OtherCommands {
    static let captureSpec = CommandSpec(
        "capture-traffic", summary: "Capture the traffic of a process or process pair. Not supported.",
        options: [
            OptionSpec("v", "via", value: "via process path", help: "Capture only if the connection is made via this helper process."),
            OptionSpec("p", "pcap", help: "Use pcap output format.")
        ],
        positionals: [PositionalSpec("process path", required: true), PositionalSpec("output file")],
        notes: [
            "Not supported: this stack has no packet capture. The filter sees flow metadata and byte counts, and the service exposes no capture "
                + "call. The command accepts Little Snitch's arguments, then exits with status 3."
        ])
    static func capture(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        throw CLIError.unsupported(
            "capture-traffic: OpenConnection has no packet capture and the service exposes no capture API. Use 'log-traffic' for per-connection byte counts.")
    }

    static let recryptSpec = CommandSpec(
        "recrypt-config", summary: "Re-encrypt the service's configuration files under another key.",
        options: [
            OptionSpec(
                "p", "password", value: "new key identifier",
                help:
                    "Identifier of the key the files are written under. The host's key provider must already hold it (the Keychain item is created "
                    + "by whoever administers the host)."
            ),
            OptionSpec(
                "c", "current-password", value: "current key identifier",
                help: "Accepted for compatibility and ignored: the service re-encrypts from the key it already holds."),
            OptionSpec("n", "dry-run", help: "Check the request and print what would happen; change nothing."),
            OptionSpec("j", "json", help: "Print the result as JSON."),
            OptionSpec(nil, "expect-revision", value: "n", help: "Fail unless the configuration is at this revision (default: the revision read just before).")
        ],
        notes: [
            "The service rewrites its own configuration, settings, state and code-requirement files, each atomically; if one fails the earlier "
                + "ones are rewritten under the old key. Administrator only.",
            "Key material never passes through this tool: it sends an identifier, not a password. Little Snitch's command copies named files; this one "
                + "takes no file paths, because this tool never reads configuration files."
        ])
    static func recrypt(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard let newKey = args.value("password") else { throw CLIError.usage("recrypt-config needs -p <new key identifier>") }
        guard !newKey.isEmpty, newKey.utf8.count <= 128, !newKey.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw CLIError.usage("the key identifier must be 1 to 128 printable characters")
        }
        let service = try ctx.service()
        let expected: UInt64
        if let given = args.value("expect-revision") {
            guard let value = UInt64(given) else { throw CLIError.usage("--expect-revision needs a number") }
            expected = value
        } else {
            expected = try await service.revisions().revision
        }
        if args.value("current-password") != nil { ctx.err("note: -c is ignored; the service re-encrypts from the key it holds") }
        if args.flag("dry-run") {
            let current = try await service.revisions().revision
            guard expected == current else { throw CLIError.failure("the service is at revision \(current), not \(expected); nothing changed") }
            ctx.out("Would re-encrypt the configuration at revision \(expected) under key '\(newKey)'. Nothing was changed.")
            return
        }
        let result = try await service.recryptConfiguration(expectedRevision: expected, newKeyIdentifier: newKey)
        if args.flag("json") {
            ctx.raw(try Format.json(result))
            return
        }
        ctx.out(
            "Re-encrypted under key '\(result.keyIdentifier)' (was '\(result.previousKeyIdentifier)'): "
                + "\(result.rewritten.joined(separator: ", ")); configuration revision \(result.revision), settings revision \(result.settingsRevision)."
        )
        ctx.err("The previous key can be removed from the Keychain once the host has restarted and opened its files with the new one.")
    }

    // MARK: debug-categories

    static let debugSpec = CommandSpec(
        "debug-categories", summary: "List or change the logging detail of the service's categories.",
        options: [
            OptionSpec("a", "add", help: "Log the named categories in more detail, keeping the others as they are."),
            OptionSpec("d", "delete", help: "Return the named categories to the default level."),
            OptionSpec("s", "set", help: "Log exactly the named categories in more detail; every other category returns to the default level."),
            OptionSpec("f", "factory-reset", help: "Return every category to the default level."),
            OptionSpec(nil, "level", value: "error|notice|info|debug", help: "The detailed level for -a and -s. Default debug."),
            OptionSpec("j", "json", help: "Print the categories as JSON.")
        ],
        positionals: [PositionalSpec("categoryName", variadic: true)],
        notes: [
            "Without an option the categories and their levels are listed (named categories only, if any are given). The default level is notice.",
            "Listing and changing need an administrator. From a terminal or scripting host they also need the permission to change settings "
                + "(see: openconnection restrictions). Levels apply to the running service and return to the default when it restarts."
        ])
    static let defaultLevel = LogLevel.notice
    static func debug(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let modes = ["add", "delete", "set", "factory-reset"].filter(args.flag)
        guard modes.count <= 1 else { throw CLIError.usage("choose only one of -a, -d, -s and -f") }
        if args.value("level") != nil && !args.flag("add") && !args.flag("set") { throw CLIError.usage("--level needs -a or -s") }
        let level: LogLevel
        if let text = args.value("level") {
            guard let parsed = LogLevel(rawValue: text.lowercased()) else {
                throw CLIError.usage("--level must be one of: \(LogLevel.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            level = parsed
        } else {
            level = .debug
        }
        let service = try ctx.service()
        var current = try await service.logCategories()
        let known = Set(current.map(\.name))
        if let unknown = args.positionals.first(where: { !known.contains($0) }) {
            throw CLIError.usage("unknown category '\(unknown)'; known: \(current.map(\.name).joined(separator: ", "))")
        }
        let names = args.positionals
        if modes.isEmpty == false {
            if modes == ["factory-reset"] {
                guard names.isEmpty else { throw CLIError.usage("-f takes no category names") }
                current = try await service.setLogCategory(name: "*", level: defaultLevel)
            } else {
                guard !names.isEmpty || modes == ["set"] else { throw CLIError.usage("name at least one category") }
                switch modes[0] {
                case "add": for name in names { current = try await service.setLogCategory(name: name, level: level) }
                case "delete": for name in names { current = try await service.setLogCategory(name: name, level: defaultLevel) }
                default:  // set
                    current = try await service.setLogCategory(name: "*", level: defaultLevel)
                    for name in names { current = try await service.setLogCategory(name: name, level: level) }
                }
            }
        }
        let shown = (names.isEmpty || !modes.isEmpty) ? current : current.filter { names.contains($0.name) }  // after a change, the whole new state
        if args.flag("json") {
            ctx.raw(try Format.json(shown))
            return
        }
        ctx.raw(Format.table(["CATEGORY", "LEVEL", "SUBSYSTEM"], shown.map { [$0.name, $0.level.rawValue, $0.subsystem] }))
    }
}
