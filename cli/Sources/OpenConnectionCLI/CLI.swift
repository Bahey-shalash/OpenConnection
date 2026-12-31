import Foundation

public struct Command: Sendable {
    public let spec: CommandSpec
    public let run: @Sendable (ParsedArguments, CommandContext) async throws -> Void
}

public enum CLI {
    public static let version = "openconnection 0.1 (original command line client for the OpenConnection service)"

    public static let commands: [Command] = [
        Command(spec: OtherCommands.captureSpec, run: OtherCommands.capture),
        Command(spec: OtherCommands.debugSpec, run: OtherCommands.debug),
        Command(spec: DNSCommands.spec, run: DNSCommands.run),
        Command(spec: HistoryCommands.eraseSpec, run: HistoryCommands.erase),
        Command(spec: HistoryCommands.acceptRollbackSpec, run: HistoryCommands.acceptRollback),
        Command(spec: ModelCommands.exportSpec, run: ModelCommands.export),
        Command(spec: ListExceptionCommand.spec, run: ListExceptionCommand.run),
        Command(spec: ExplainCommand.spec, run: ExplainCommand.run),
        Command(spec: NewActivityCommand.spec, run: NewActivityCommand.run),
        Command(spec: PolicyFileCommand.spec, run: PolicyFileCommand.run),
        Command(spec: ProposeRuleCommand.spec, run: ProposeRuleCommand.run),
        Command(spec: SettingsCommands.listSpec, run: SettingsCommands.list),
        Command(spec: LogCommands.logSpec, run: LogCommands.log),
        Command(spec: LogCommands.logTrafficSpec, run: LogCommands.logTraffic),
        Command(spec: ManagementCommands.profileSpec, run: ManagementCommands.profile),
        Command(spec: SettingsCommands.readSpec, run: SettingsCommands.read),
        Command(spec: OtherCommands.recryptSpec, run: OtherCommands.recrypt),
        Command(spec: ModelCommands.restoreSpec, run: ModelCommands.restore),
        Command(spec: SettingsCommands.restrictionsSpec, run: SettingsCommands.restrictions),
        Command(spec: ManagementCommands.ruleGroupSpec, run: ManagementCommands.ruleGroup),
        Command(spec: RuleCommand.spec, run: RuleCommand.run),
        Command(spec: ProtectionCommands.modeSpec, run: ProtectionCommands.mode),
        Command(spec: ProtectionCommands.pauseSpec, run: ProtectionCommands.pause),
        Command(spec: ProtectionCommands.resumeSpec, run: ProtectionCommands.resume),
        Command(spec: StatusCommand.spec, run: StatusCommand.run),
        Command(spec: ManagementCommands.updateSpec, run: ManagementCommands.updateRuleGroups),
        Command(spec: SettingsCommands.writeSpec, run: SettingsCommands.write)
    ]

    static let globalOptions = [
        OptionSpec(
            "u", "user", value: "user name or numeric ID",
            help: "Run on behalf of a user. The service takes the user from the kernel, so only your own user is accepted."),
        OptionSpec("v", "version", help: "Print the version."),
        OptionSpec(nil, "service", value: "mach name", help: "Mach service name of the policy service (or OPENCONNECTION_SERVICE)."),
        OptionSpec(nil, "team", value: "team ID", help: "Developer team that must have signed the service (OPENCONNECTION_TEAM)."),
        OptionSpec(nil, "bundle-id", value: "identifier", help: "Bundle identifier the service must have (OPENCONNECTION_BUNDLE_ID)."),
        OptionSpec(nil, "code-hash", value: "40 hex digits", help: "Pin an exact code-directory hash instead of team and bundle (OPENCONNECTION_CODE_HASH)."),
        OptionSpec(nil, "timeout", value: "seconds", help: "How long to wait for each service reply. Default 10, at most 60."),
        OptionSpec(nil, "user-service", help: "The service is a per-user service, not a privileged system one.")
    ]

    public static var overview: String {
        var lines = [
            "usage: openconnection [-hv] [-u <user>] [--service <name> (--team <id> --bundle-id <id> | --code-hash <hex>)] command [<command args>]", "",
            "Options:"
        ]
        lines += CommandSpec.optionLines([OptionSpec("h", "help", help: "Print this list of commands and options.")] + globalOptions)
        lines += ["", "Commands:"]
        let width = commands.map(\.spec.name.count).max() ?? 0
        for c in commands.sorted(by: { $0.spec.name < $1.spec.name }) {
            lines.append("  " + c.spec.name.padding(toLength: width + 2, withPad: " ", startingAt: 0) + c.spec.summary)
        }
        lines += [
            "", "For more information about a command use", "", "    openconnection <command> --help", "",
            "Exit status: 0 success, 1 failure, 2 usage error, 3 not supported by this stack.", ""
        ]
        return lines.joined(separator: "\n")
    }

    /// Whether a global-option token takes the next argument as its value: `--user`, or a short cluster whose last letter is a
    /// valued option with nothing attached, such as `-u` or `-vu`. `-uroot` and `--user=root` carry their own value (BUG-CLI-05).
    static func takesNextArgument(_ token: String) -> Bool {
        if token.hasPrefix("--") {
            return globalOptions.contains { $0.value != nil && "--" + $0.long == token }
        }
        let letters = Array(token.dropFirst())
        let valuedShort = Set(globalOptions.compactMap { $0.value != nil ? $0.short : nil })
        guard let position = letters.firstIndex(where: { valuedShort.contains($0) }) else { return false }
        return position == letters.count - 1
    }

    /// Runs one invocation (arguments without the program name) and returns the exit status.
    public static func run(_ arguments: [String], env: CLIEnvironment) async -> Int32 {
        do {
            let status = try await execute(arguments, env: env)
            guard status == 0, let failure = env.stdout.failure else { return status }
            throw CLIError.failure("the output is not complete: \(failure)")
        } catch let error as CLIError {
            env.stderr.write("openconnection: \(shown(error.message))\n")
            return error.kind.rawValue
        } catch let error as ParseError {
            env.stderr.write("openconnection: \(shown("\(error)"))\n")
            return CLIError.Kind.usage.rawValue
        } catch {
            env.stderr.write("openconnection: \(shown(Format.describe(error)))\n")
            return CLIError.Kind.failure.rawValue
        }
    }

    /// An error message as it goes to the terminal: its own lines, with nothing in them that can drive it (a message can quote a name).
    private static func shown(_ message: String) -> String {
        message.split(separator: "\n", omittingEmptySubsequences: false).map { Format.printable(String($0)) }.joined(separator: "\n")
    }
    static func execute(_ arguments: [String], env: CLIEnvironment) async throws -> Int32 {
        // Global options come before the command name.
        var index = 0
        var globals: [String] = []
        while index < arguments.count, arguments[index].hasPrefix("-"), arguments[index] != "-" {
            let a = arguments[index]
            globals.append(a)
            index += 1
            if takesNextArgument(a), index < arguments.count {
                globals.append(arguments[index])
                index += 1
            }
        }
        let parsed = try ArgumentParser.parse(globals, options: globalOptions, positionals: [])
        if parsed.flag("version") {
            env.stdout.write(version + "\n")
            return 0
        }
        guard index < arguments.count else {
            (parsed.helpRequested ? env.stdout : env.stderr).write(overview)
            return parsed.helpRequested ? 0 : CLIError.Kind.usage.rawValue
        }
        let name = arguments[index]
        if name == "help" {
            guard let topic = arguments.dropFirst(index + 1).first(where: { !$0.hasPrefix("-") }) else {
                env.stdout.write(overview)
                return 0
            }
            guard let command = commands.first(where: { $0.spec.name == topic }) else {
                throw CLIError.usage("unknown command '\(topic)'; run 'openconnection --help' for the list")
            }
            env.stdout.write(command.spec.help)
            return 0
        }
        if parsed.helpRequested && name.isEmpty {
            env.stdout.write(overview)
            return 0
        }
        guard let command = commands.first(where: { $0.spec.name == name }) else {
            throw CLIError.usage("unknown command '\(name)'; run 'openconnection --help' for the list")
        }
        let args = try ArgumentParser.parse(Array(arguments[(index + 1)...]), spec: command.spec)
        if args.helpRequested {
            env.stdout.write(command.spec.help)
            return 0
        }
        if parsed.helpRequested {
            env.stdout.write(command.spec.help)
            return 0
        }

        if let user = parsed.value("user") {
            let id = UInt32(user) ?? env.userIDForName(user)
            guard let id else { throw CLIError.usage("unknown user '\(user)'") }
            guard id == env.currentUserID else {
                throw CLIError.failure("cannot act for user \(id): the service decides the user from this process, which runs as \(env.currentUserID)")
            }
        }
        var connection = ConnectionOptions()
        // The tool signed with the app knows its service. A variable some program left behind must not point it to another one without a word.
        let e = env.installedService == nil ? env.environment : [:]
        connection.serviceName = parsed.value("service") ?? e["OPENCONNECTION_SERVICE"]
        connection.team = parsed.value("team") ?? e["OPENCONNECTION_TEAM"]
        connection.bundleIdentifier = parsed.value("bundle-id") ?? e["OPENCONNECTION_BUNDLE_ID"]
        connection.codeHash = parsed.value("code-hash") ?? e["OPENCONNECTION_CODE_HASH"]
        // Nothing named at all: the copy shipped in the app talks to the installed service of its own team.
        if let installed = env.installedService, connection.serviceName == nil, connection.team == nil, connection.bundleIdentifier == nil,
            connection.codeHash == nil
        {
            connection.serviceName = installed.serviceName
            connection.team = installed.team
            connection.bundleIdentifier = installed.bundleIdentifier
        }
        connection.privileged = !parsed.flag("user-service")
        if let t = parsed.value("timeout") {
            guard let seconds = Double(t), seconds > 0, seconds <= 60 else { throw CLIError.usage("--timeout needs seconds between 0 and 60") }
            connection.timeoutSeconds = seconds
        }
        let context = CommandContext(env: env, connection: connection)
        try await command.run(args, context)
        return 0
    }
}
