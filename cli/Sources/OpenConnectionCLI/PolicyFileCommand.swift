import Foundation
import PolicyCore
import PolicyWire

/// `policy-file`: check a folder of blocklists, compare it with the lists in force, apply it, and write one.
enum PolicyFileCommand {
    static let spec = CommandSpec(
        "policy-file", summary: "Check, compare, apply or write a folder of plain blocklists with one JSON file.",
        options: [
            OptionSpec("n", "name", value: "host name", help: "Without the service: tell what the folder's lists do with this name."),
            OptionSpec("p", "profile", value: "profile", help: "With --name: while this profile of the file is active."),
            OptionSpec("d", "diff", help: "Compare with the lists in force and print the approval code. Changes nothing."),
            OptionSpec("a", "apply", value: "approval code", help: "Apply exactly the change --diff showed."),
            OptionSpec(nil, "allow-unblocking", help: "With --apply: agree that something blocked now gets through."),
            OptionSpec("e", "export", help: "Write the lists in force as a policy file with this name, and the lists beside it."),
            OptionSpec("l", "list", value: "blocklist", repeatable: true, help: "With --export: these blocklists instead of those a policy file made."),
            OptionSpec("v", "verbose", help: "Show every name instead of the first ten."), OptionSpec("j", "json", help: "With --diff: print JSON.")
        ], positionals: [PositionalSpec("policy file", required: true)],
        notes: [
            "Editing the files changes nothing until --apply. A file whose mode is \"preview\" cannot be applied.",
            "--apply first writes the lists it replaces to the folder 'previous' beside the policy file and prints the command that goes back.",
            "Lists that a policy file made and this one does not have are removed. Other lists and all rules are left alone.",
            "Example: 'policy-file lists/policy.json --diff', then 'policy-file lists/policy.json --apply 1a2b3c4d5e6f7a8b'."
        ])

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard let path = args.positionals.first else { throw CLIError.usage("name the policy file") }
        let actions = [args.value("name") != nil, args.flag("diff"), args.value("apply") != nil, args.flag("export")]
        guard actions.count(where: { $0 }) <= 1 else { throw CLIError.usage("--name, --diff, --apply and --export exclude each other") }
        for (option, action, given) in [
            ("--profile", "--name", args.value("profile") != nil && !actions[0]), ("--json", "--diff", args.flag("json") && !actions[1]),
            ("--allow-unblocking", "--apply", args.flag("allow-unblocking") && !actions[2]), ("--list", "--export", !args.all("list").isEmpty && !actions[3])
        ] where given { throw CLIError.usage("\(option) needs \(action)") }
        if args.flag("export") { return try await export(to: path, args, ctx) }
        let folder = try read(path, ctx)
        if let name = args.value("name") { return try look(up: name, in: folder, args, ctx) }
        if args.flag("diff") { return try await compare(folder, args, ctx) }
        if let code = args.value("apply") { return try await apply(folder, code, args, ctx) }
        check(folder, args, ctx)
    }

    // MARK: reading

    struct Folder {
        var path: String
        var contents: PolicyFolder
        var file: PolicyFile { contents.file }
        var lists: [PolicyFileList] { contents.lists }
        var directory: String { (path as NSString).deletingLastPathComponent }
    }
    /// The policy file and all its lists. One that cannot be read, or holds no name, fails the whole command: nothing works with a part.
    private static func read(_ path: String, _ ctx: CommandContext) throws -> Folder {
        let directory = (path as NSString).deletingLastPathComponent
        do {
            let contents = try PolicyFolder(try ctx.env.readFile(path), isPublicSuffix: isPublicSuffix(ctx)) { try ctx.env.readListFile($0, directory) }
            return Folder(path: path, contents: contents)
        } catch let error as PolicyFileError { throw CLIError.failure("\(path) cannot be used:", lines: error.problems) }
    }

    /// Whether a name is one that stands for every site under it, as far as this copy of the tool can tell.
    private static func isPublicSuffix(_ ctx: CommandContext) -> @Sendable (String) -> Bool { ctx.env.publicSuffixTest() ?? { _ in false } }

    /// The lines of a list that were not used, with the reason where one is known.
    static func rejected(_ list: PolicyFileList) -> [String] {
        list.rejectedLines.map { line in "line \(line)" + (list.publicSuffixes[line].map { ": \($0) would block every site under it" } ?? "") }
    }
    /// Said once with a check or a comparison, so that a silent tool means the names were looked at.
    private static func noteMissingSuffixes(_ ctx: CommandContext) {
        guard ctx.env.publicSuffixTest() == nil else { return }
        ctx.err("This copy of the tool cannot tell names such as co.uk, which would block every site under them. The service refuses them on --apply.")
    }

    private static func check(_ folder: Folder, _ args: ParsedArguments, _ ctx: CommandContext) {
        for list in folder.lists {
            var parts = [Format.count(list.names.count, "name")]
            if !list.repeatedLines.isEmpty { parts.append(Format.count(list.repeatedLines.count, "repeated line")) }
            if list.removedByList > 0 { parts.append("\(Format.count(list.removedByList, "name")) taken out by its own @@ lines") }
            ctx.out("\(list.source.id) (\(list.source.path)): " + parts.joined(separator: ", "))
            show(rejected(list), as: ("rejected", "rejected"), args, ctx)
        }
        noteMissingSuffixes(ctx)
        ctx.out("Exceptions: \(folder.file.exceptions.count). Profiles: \(folder.file.profiles.keys.sorted().joined(separator: ", ")).")
        ctx.out(
            folder.file.mode == .preview
                ? "Valid. The mode is preview, so it cannot be applied." : "Valid. Nothing was applied; --diff shows what it would change.")
    }

    /// What each list does with a name, decided by the matcher the DNS proxy uses, on the folder's own lists and profiles only.
    private static func look(up text: String, in folder: Folder, _ args: ParsedArguments, _ ctx: CommandContext) throws {
        guard let name = HostArgument.name(text) else { throw CLIError.usage("'\(text)' is not a host name") }
        let profile = args.value("profile")
        if let profile, folder.file.profiles[profile] == nil { throw CLIError.failure("the policy file has no profile '\(profile)'") }
        let empty = Configuration(policy: Policy(rules: []))
        var deniers: [String] = []
        for list in folder.lists {
            let one = try PolicyFilePlan(folder.file, lists: [list], current: empty).applied(to: empty)
            let engine = try PolicyEngine(policy: one.policy(forProfile: profile))
            let decision = DNSBlockMatcher(engine: engine).decision(name: name, process: nil, now: ctx.env.now())
            if let entry = decision.flatMap({ engine.explain(ruleID: $0.ruleID) })?.destination {
                deniers.append(list.source.id)
                ctx.out("\(list.source.id): blocks \(name) with \(entry) (\(list.source.path), line \(list.lines[entry] ?? 0))")
            }
            for item in engine.exceptions(for: name, at: ctx.env.now()) { ctx.out("\(list.source.id): exception \(item.exception.id) leaves \(name) out") }
        }
        ctx.out(deniers.isEmpty ? "No list of the folder blocks \(name)." : "Blocked by: " + deniers.joined(separator: ", "))
    }

    // MARK: comparing and applying

    private static func compare(_ folder: Folder, _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let snapshot = try await service.completeConfiguration()
        let plan = try plan(folder, snapshot)
        noteMissingSuffixes(ctx)
        if args.flag("json") {
            struct Report: Codable {
                var approvalCode: String
                var changes: Bool
                var unblocks: Bool
                var added: [String: [String]]
                var removed: [String: [String]]
                var newlyBlocked: [String]
                var newlyUnblocked: [String]
                var partlyUnblocked: [String]
                var alsoAllowedByRules: [AllowedListName]
                var rejectedLines: [String: [Int]]
            }
            func byList(_ names: (PolicyFilePlan.ListChange) -> [String]) -> [String: [String]] {
                Dictionary(uniqueKeysWithValues: plan.lists.map { ($0.list.source.id, names($0)) })
            }
            let report = Report(
                approvalCode: try plan.approvalCode(), changes: !plan.isEmpty, unblocks: plan.weakens, added: byList(\.added), removed: byList(\.removed),
                newlyBlocked: plan.newlyBlocked, newlyUnblocked: plan.newlyUnblocked,
                partlyUnblocked: plan.partlyUnblocked,
                alsoAllowedByRules: try plan.allowedNames(in: snapshot.configuration, now: ctx.env.now()),
                rejectedLines: Dictionary(uniqueKeysWithValues: plan.lists.map { ($0.list.source.id, $0.list.rejectedLines) }))
            return ctx.raw(try Format.json(report))
        }
        let titles = try await GroupNames.load(from: service, for: snapshot.configuration.policy.groups ?? [])
        try PolicyFileReport(args: args, ctx: ctx, titles: titles).print(plan, snapshot)
        if plan.isEmpty { return }
        try await showRecentEffect(plan, snapshot, service, args, ctx)
        if folder.file.mode == .preview { return ctx.out("The mode is preview, so it cannot be applied.") }
        ctx.out("Nothing was changed. To apply exactly this:")
        ctx.out("  " + (try command(folder.path, plan)))
    }

    /// Hosts that programs reached in the last week and that the lists would block from now on.
    private static func showRecentEffect(
        _ plan: PolicyFilePlan, _ snapshot: ConfigurationSnapshot, _ service: any ServiceAPI, _ args: ParsedArguments, _ ctx: CommandContext
    ) async throws {
        guard !plan.newlyBlocked.isEmpty else { return }
        var rows: [TrafficDestinationRow] = []
        let page = 1000
        var readWhole = false
        // One page more than is looked at tells whether anything is left.
        for offset in 0...5 where !readWhole {
            var query = TrafficDestinationsQuery(limit: offset < 5 ? page : 1, offset: offset * page)
            query.windowSeconds = 7 * 86_400
            query.outcome = .allowed
            guard let found = try? await service.trafficDestinations(query) else {
                ctx.out("Effect on recent connections: the history cannot be read.")
                return
            }
            if offset < 5 { rows += found }
            readWhole = found.count < query.limit
        }
        let hosts = Set(try plan.newlyBlocked(among: rows.map(\.host), in: snapshot.configuration, profile: snapshot.activeProfileID, now: ctx.env.now()))
        // Two users can have reached the same host with one program.
        var listed = Set<String>()
        let affected = rows.filter { hosts.contains($0.host) }.map { "\($0.host) (\(($0.process as NSString).lastPathComponent))" }
            .filter { listed.insert($0).inserted }
        show(affected, as: ("reached in the last 7 days and blocked from now on", "reached in the last 7 days and blocked from now on"), args, ctx)
        if !readWhole {
            ctx.out("The history of the last 7 days is too long to read whole: only the latest \(rows.count) entries were looked at.")
        } else if affected.isEmpty {
            ctx.out("Nothing in the last 7 days of history would have been blocked by the new names.")
        }
    }

    private static func apply(_ folder: Folder, _ code: String, _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard folder.file.mode == .enforce else { throw CLIError.failure("the policy file's mode is preview; set it to \"enforce\" to apply it") }
        let service = try ctx.service()
        let snapshot = try await service.completeConfiguration()
        let plan = try plan(folder, snapshot)
        guard !plan.isEmpty else { return ctx.out("Nothing to change.") }
        guard try plan.approvalCode() == code.lowercased() else {
            throw CLIError.failure("this is not the change that code stands for: a file or the lists in force changed since. Look at --diff again")
        }
        guard !plan.weakens || args.flag("allow-unblocking") else {
            throw CLIError.failure("something blocked now would get through (see --diff); add --allow-unblocking to agree")
        }
        guard let change = try plan.change(of: snapshot.revision) else {
            throw CLIError.failure("the changed lists are too long to send in one change (8 MiB)")
        }
        let managed = (snapshot.configuration.policy.groups ?? []).filter(PolicyFilePlan.isManaged).map(\.id)
        let previous = try PolicyFile.exporting(managed, of: snapshot.configuration, isPublicSuffix: isPublicSuffix(ctx))
        let previousPath = (folder.directory as NSString).appendingPathComponent(PolicyFolder.previousPath)
        try write(previous, to: PolicyFolder.previousPath, in: folder.directory, replacing: true, ctx)
        let result = try await service.updateConfiguration(change)
        ctx.out("Applied (revision \(result.revision)).")
        let back = try PolicyFolder(previous).plan(for: plan.applied(to: snapshot.configuration))
        if !back.isEmpty {
            ctx.out("To go back:")
            ctx.out("  " + (try command(previousPath, back)))
        }
    }

    private static func plan(_ folder: Folder, _ snapshot: ConfigurationSnapshot) throws -> PolicyFilePlan {
        do { return try folder.contents.plan(for: snapshot.configuration) } catch let error as PolicyFileError {
            throw CLIError.failure("\(folder.path) cannot be used:", lines: error.problems)
        }
    }
    private static func command(_ path: String, _ plan: PolicyFilePlan) throws -> String {
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "openconnection policy-file \(quoted) --apply \(try plan.approvalCode())" + (plan.weakens ? " --allow-unblocking" : "")
    }

    // MARK: writing

    private static func export(to path: String, _ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let snapshot = try await service.completeConfiguration()
        let all = (snapshot.configuration.policy.groups ?? []).filter(\.isBlocklist)
        let names = try await GroupNames.load(from: service, for: all)
        let wanted = try args.all("list").map { try ManagementCommands.match($0, in: all.map { ($0.id, names[$0.id]) }, what: "blocklist") }
        let chosen = wanted.isEmpty ? all.filter(PolicyFilePlan.isManaged).map(\.id) : wanted
        guard !chosen.isEmpty else { throw CLIError.failure("no list came from a policy file; name blocklists with --list") }
        let export: PolicyFile.Export
        let titles = Dictionary(chosen.map { ($0, names.title($0)) }, uniquingKeysWith: { first, _ in first })
        do {
            export = try PolicyFile.exporting(chosen, of: snapshot.configuration, titles: titles, isPublicSuffix: isPublicSuffix(ctx))
        } catch let error as PolicyFileError {
            throw CLIError.failure(error.problems.first ?? "", lines: Array(error.problems.dropFirst()))
        }
        let folder = (path as NSString).deletingLastPathComponent
        for name in [(path as NSString).lastPathComponent] + export.file.lists.map(\.path) where try ctx.env.listFileExists(name, folder) {
            throw CLIError.failure("there is a file \(name) already; choose another folder")
        }
        try write(export, to: (path as NSString).lastPathComponent, in: folder, replacing: false, ctx)
        ctx.out("Wrote \(path) and \(Format.count(export.file.lists.count, "list")) beside it.")
        for loss in export.losses { ctx.err("Not in the file: \(loss)") }
    }
    /// Writes the policy file as `path` below `folder` and its lists beside it.
    private static func write(_ export: PolicyFile.Export, to path: String, in folder: String, replacing: Bool, _ ctx: CommandContext) throws {
        for file in export.files(as: path) { try ctx.env.writeListFile(file.data, file.path, folder, replacing) }
    }

    /// `items` below their count: the first ten, or all of them with `--verbose`.
    static func show(_ items: [String], as title: (one: String, many: String), _ args: ParsedArguments, _ ctx: CommandContext) {
        guard !items.isEmpty else { return }
        ctx.out("  \(Format.count(items.count, title.one, title.many)):")
        let shown = args.flag("verbose") ? items : Array(items.prefix(10))
        for item in shown { ctx.out("    \(item)") }
        if shown.count < items.count { ctx.out("    and \(items.count - shown.count) more (--verbose shows all)") }
    }
}
