import AgentClient
import Foundation
import PolicyCore
import PolicyWire

/// The backup file written by `export-model`. A plain JSON document: original format, not the vendor's.
public struct ModelFile: Codable {
    public static let formatName = "OpenConnection.Model"
    public var format: String
    public var schema: Int
    public var exportedAt: Date
    public var userID: UInt32
    public var revision: UInt64
    public var settingsRevision: UInt64
    public var activeProfileID: String?
    public var effectiveMode: OperationMode
    public var configuration: Configuration
    /// The service's settings object, or nil when none was ever saved.
    public var settings: JSONValue?
}

enum ModelCommands {
    static let exportSpec = CommandSpec(
        "export-model", summary: "Export the whole data model (rules, groups, profiles, settings) as JSON.",
        options: [
            OptionSpec("f", "force", help: "Replace the output file if it exists."),
            OptionSpec(
                nil, "format", value: "model|lsbackup",
                help: "model (default): this tool's own lossless file. lsbackup: the vendor's JSON backup format, for interchange."),
            OptionSpec(
                nil, "clone-extensions", help: "With --format lsbackup: add x-openconnection keys so a restore here loses nothing the format has no key for."),
            OptionSpec(nil, "strict", help: "With --format lsbackup: refuse to write if anything would be lost.")
        ],
        positionals: [PositionalSpec("output file")],
        notes: [
            "Without an output file the JSON goes to standard output. Files are created with owner-only permissions.",
            "The model is read through the service; it is a snapshot at one configuration revision.",
            "--format lsbackup writes what the vendor's backup contains as far as it is known (build 8015). Rules the format cannot state are left "
                + "out and everything dropped is listed on standard error."
        ])

    /// `model` (default) or `lsbackup`; `auto` only where the caller allows it.
    static func format(_ args: ParsedArguments, allowed: [String], default fallback: String) throws -> String {
        let chosen = (args.value("format") ?? fallback).lowercased()
        guard allowed.contains(chosen) else { throw CLIError.usage("--format must be one of: " + allowed.joined(separator: ", ")) }
        return chosen
    }

    static func export(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let format = try format(args, allowed: ["model", "lsbackup"], default: "model")
        if format == "model" {
            for option in ["clone-extensions", "strict"] where args.flag(option) { throw CLIError.usage("--\(option) only applies to --format lsbackup") }
        }
        let service = try ctx.service()
        let snapshot = try await service.completeConfiguration()
        let settings = try await service.settings()
        if format == "lsbackup" {
            try await exportBackup(snapshot: snapshot, settings: settings, userID: service.principal.userID, args, ctx)
            return
        }
        let model = ModelFile(
            format: ModelFile.formatName, schema: 1, exportedAt: ctx.env.now(), userID: service.principal.userID,
            revision: snapshot.revision, settingsRevision: settings.revision, activeProfileID: snapshot.activeProfileID,
            effectiveMode: snapshot.effectiveMode, configuration: snapshot.configuration,
            settings: settings.data.isEmpty ? nil : try JSONValue.parse(settings.data))
        let text = try Format.json(model) + "\n"
        if let path = args.positionals.first {
            try ctx.env.writeFile(path, Data(text.utf8), args.flag("force"))
            ctx.err(
                "Exported revision \(snapshot.revision): \(snapshot.configuration.policy.rules.count) rules, "
                    + "\((snapshot.configuration.policy.groups ?? []).count) groups, \(snapshot.configuration.profiles.count) profiles -> \(path)"
            )
        } else {
            ctx.env.stdout.write(text)
        }
    }

    static let restoreSpec = CommandSpec(
        "restore-model", summary: "Replace the current data model with a backup made by export-model (or a vendor-format .lsbackup).",
        options: [
            OptionSpec("l", "list-users", help: "Do not restore; list the users that own rules in the file."),
            OptionSpec(
                "m", "map-users", value: "backupUID > localUID, ...", repeatable: true,
                help: "Map owners of per-user rules. With a map, rules of users not in it are dropped."),
            OptionSpec("p", "password", value: "encryption key", help: "Accepted for compatibility but unsupported: model and .lsbackup files are plain JSON."),
            OptionSpec("t", "preserve-terminal-access", help: "If Terminal access is enabled now, keep it enabled whatever the file says."),
            OptionSpec("n", "dry-run", help: "Check the file and show what would change, without writing."),
            OptionSpec(nil, "format", value: "auto|model|lsbackup", help: "File format. auto (default) recognises both by their content."),
            OptionSpec(nil, "expect-revision", value: "n", help: "Abort unless the service is at this configuration revision."),
            OptionSpec(nil, "no-settings", help: "Restore rules, groups and profiles only; leave settings alone."),
            OptionSpec(nil, "strict", help: "For .lsbackup files: refuse to restore if anything in the file cannot be carried over."),
            OptionSpec(
                nil, "backup-current", value: "file", help: "Before restoring, save the current model to this file (this tool's own format, owner-only).")
        ],
        positionals: [PositionalSpec("input file")],
        notes: [
            "Without an input file the model is read from standard input.",
            "The write is checked against the revision read just before it: if anyone else changes the configuration in between, the restore is "
                + "refused and nothing changes.",
            "The restore needs the service's write permission (see: openconnection restrictions).",
            ".lsbackup files are validated through the codec first. Anything the file holds that this stack cannot represent is listed on standard "
                + "error (and fails the restore with --strict). The file's global defaults are merged key by key over the current settings; vendor "
                + "encrypted configuration files are not read. A file written by a different build than 8015 is read and the difference is reported."
        ])

    static func parseUserMap(_ texts: [String]) throws -> [UInt32: UInt32] {
        var map: [UInt32: UInt32] = [:]
        for text in texts {
            for pair in text.split(separator: ",") {
                let parts = pair.split(separator: ">", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, let from = UInt32(parts[0]), let to = UInt32(parts[1]) else {
                    throw CLIError.usage("cannot read user map '\(pair)'; use backupUID > localUID")
                }
                map[from] = to
            }
        }
        return map
    }

    /// What a restore needs, whatever the file format was.
    struct Prepared {
        var configuration: Configuration
        /// Settings to write. For a model file the whole object; for .lsbackup the keys to merge over the current settings.
        var settings: JSONValue?
        var mergeSettings: Bool
        var sourceText: String
        var dropped: Int
    }

    static func detectFormat(_ requested: String, _ data: Data) -> String {
        guard requested == "auto" else { return requested }
        guard LSBackup.sniff(data) != .json else {
            if let top = try? PolicyCore.JSONValue(parsing: data), case .object(let members) = top, members["format"] == nil,
                members.keys.contains(where: { LSBackupKeys.topLevel.contains($0) })
            {
                return "lsbackup"
            }
            return "model"
        }
        // ODREPLOG / LTSN / bplist files are the vendor's other formats: the backup reader names them in its error.
        return LSBackup.sniff(data) == .unknown ? "model" : "lsbackup"
    }

    /// The report goes to standard error: the version difference, every loss, and a count of the rest.
    static func printReport(_ report: LSBackupReport, _ ctx: CommandContext) {
        if let mismatch = report.versionMismatch {
            ctx.err(
                "warning: " + (mismatch.found.map { "the backup was written by build \($0)" } ?? "the backup has no build number")
                    + "; this tool follows build \(mismatch.expected)")
        }
        let losses = report.lossFindings
        for finding in losses.prefix(25) { ctx.err("  " + finding.description) }
        if losses.count > 25 { ctx.err("  ... and \(losses.count - 25) more") }
        let skipped = report.findings.filter { $0.ruleSkipped && !$0.isLoss }.reduce(0) { $0 + $1.count }
        if skipped > 0 { ctx.err("  \(skipped) temporary, expired or unmapped rule(s) were not carried over") }
    }

    static func exportBackup(snapshot: ConfigurationSnapshot, settings: SettingsSnapshot, userID: UInt32, _ args: ParsedArguments, _ ctx: CommandContext)
        async throws
    {
        var defaults: [String: PolicyCore.JSONValue] = [:]
        if !settings.data.isEmpty {
            guard case .object(let members) = try PolicyCore.JSONValue(parsing: settings.data) else {
                throw CLIError.failure("the service's settings are not a JSON object")
            }
            defaults = members
            if let stored = try JSONValue.parse(settings.data).lookup("settings") {
                defaults[BackupSettings.appKey] = try PolicyCore.JSONValue(parsing: BackupSettings.forApp(stored).encoded())
            }
        }
        let options = LSBackupExportOptions(
            exportDate: ctx.env.now(), includeCloneExtensions: args.flag("clone-extensions"), additionalUserIDs: [userID],
            globalDefaults: defaults, failOnLoss: args.flag("strict"))
        var configuration = snapshot.configuration
        let names = try GroupNames(settings: settings.data, groups: configuration.policy.groups ?? [])
        configuration.policy.groups = configuration.policy.groups?.map(names.described)
        let result: LSBackupExportResult
        do { result = try LSBackup.export(configuration, options: options) } catch LSBackupError.lossy(let findings) {
            throw CLIError.failure("not exported: information would be lost (\(findings.count)):", lines: findings.map { "  - \($0)" })
        } catch let error as LSBackupError {
            throw CLIError.failure("not exported: \(error)")
        }
        if let path = args.positionals.first {
            try ctx.env.writeFile(path, result.data, args.flag("force"))
            ctx.err(
                "Exported revision \(snapshot.revision) as .lsbackup: \(result.report.carriedRuleCount) of \(result.report.sourceRuleCount) rules, "
                    + "\(result.document.groups.count) groups, \(result.document.profiles.count) profiles -> \(path)"
            )
        } else {
            ctx.env.stdout.write(String(decoding: result.data, as: UTF8.self))
        }
        printReport(result.report, ctx)
    }

    static func prepareModel(_ data: Data, userMap: [UInt32: UInt32], list: Bool, _ ctx: CommandContext) throws -> Prepared? {
        let model: ModelFile
        do { model = try WireCoding.decoder.decode(ModelFile.self, from: data) } catch {
            throw CLIError.failure("this is not a readable model file (\(error is DecodingError ? "malformed JSON or wrong shape" : "\(error)"))")
        }
        guard model.format == ModelFile.formatName else { throw CLIError.failure("unknown file format '\(model.format)'") }
        guard model.schema == 1 else { throw CLIError.failure("unsupported model schema \(model.schema)") }

        if list {
            let rules = model.configuration.policy.rules
            var counts = Dictionary(rules.individual.map { ($0.userID, 1) }, uniquingKeysWith: +)
            // The packed entries of long lists belong to nobody in particular.
            let entries = rules.count - rules.individual.count
            if entries > 0 { counts[nil, default: 0] += entries }
            ctx.out("Exported by user \(model.userID) at revision \(model.revision)")
            for key in counts.keys.sorted(by: { ($0 ?? .max) < ($1 ?? .max) }) {
                ctx.out("  \(key.map { "user \($0)" } ?? "all users (global rules)"): \(counts[key]!) rules")
            }
            return nil
        }
        var configuration = model.configuration
        var dropped = 0
        if !userMap.isEmpty {
            configuration.policy.rules = configuration.policy.rules.mapIndividual { rule in
                guard let owner = rule.userID else { return rule }
                guard let mapped = userMap[owner] else {
                    dropped += 1
                    return nil
                }
                var copy = rule
                copy.userID = mapped
                return copy
            }
        }
        do { try configuration.validate() } catch { throw CLIError.failure("the model in the file is not valid: \(error)") }
        return Prepared(
            configuration: configuration, settings: model.settings, mergeSettings: false, sourceText: "a model exported at revision \(model.revision)",
            dropped: dropped)
    }

    static func prepareBackup(_ data: Data, userMap: [UInt32: UInt32], list: Bool, args: ParsedArguments, _ ctx: CommandContext) throws -> Prepared? {
        let sniffed = LSBackup.sniff(data)
        if sniffed == .replicatedLog || sniffed == .legacy {
            throw CLIError.unsupported(
                "this is the vendor's own configuration file (\(sniffed == .legacy ? "legacy" : "configuration*.xpl")), which may be encrypted; "
                    + "only JSON backups (.lsbackup) are read"
            )
        }
        if list {
            let document: LSBackupDocument
            do { document = try LSBackup.decode(data).document } catch { throw CLIError.failure("this is not a readable .lsbackup file (\(error))") }
            ctx.out("Backup written by build \(document.bundleVersion.map(String.init) ?? "unknown")")
            for user in LSBackup.users(in: document) {
                ctx.out(String(format: "%6d: %@ %@ (%ld rules)", user.uid, user.name ?? "", user.fullName ?? "", user.ruleCount))
            }
            let shared = document.rules.filter { $0.uid == nil }.count
            if shared > 0 { ctx.out("       rules of all users (no uid): \(shared)") }
            return nil
        }
        let options = LSBackupImportOptions(userMapping: userMap.isEmpty ? nil : userMap, now: ctx.env.now(), failOnLoss: args.flag("strict"))
        let result: LSBackupImportResult
        do { result = try LSBackup.import(data, options: options) } catch LSBackupError.lossy(let findings) {
            for finding in findings.prefix(25) { ctx.err("  " + finding.description) }
            throw CLIError.failure("the backup holds \(findings.count) item(s) this stack cannot carry over; nothing was restored (--strict)")
        } catch { throw CLIError.failure("this is not a usable .lsbackup file: \(error)") }
        printReport(result.report, ctx)
        if let id = result.defaultProfileID {
            ctx.err("  note: the backup's default profile (\(id)) is not applied; use 'openconnection profile -a' to activate it")
        }
        var settings: JSONValue?
        if !result.globalDefaults.isEmpty {
            settings = try JSONValue.parse(PolicyCore.JSONValue.object(result.globalDefaults).jsonData)
        }
        let dropped = result.report.findings.filter { $0.ruleSkipped && $0.message.contains("user mapping") }.reduce(0) { $0 + $1.count }
        let built = result.document.bundleVersion.map { "a backup written by build \($0)" } ?? "a backup"
        return Prepared(configuration: result.configuration, settings: settings, mergeSettings: true, sourceText: built, dropped: dropped)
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

    /// On a new Mac or another account a person has another number, and rules for a number nobody there has apply to nobody.
    private static func noteRulesOfAnotherUser(_ configuration: Configuration, me: UInt32, _ ctx: CommandContext) {
        let people = Set(configuration.policy.rules.compactMap(\.userID).filter { (500...UInt32(Int32.max)).contains($0) })
        guard me >= 500, let first = people.min(), !people.contains(me) else { return }
        let numbers = people.sorted().map { "user \($0)" }.joined(separator: ", ")
        ctx.err("note: the file has no rules for you (user \(me)), only for \(numbers); --map-users '\(first) > \(me)' makes those of \(first) yours")
    }

    /// The service goes on updating a subscribed list whatever a restore brings. Without its rules, what the list blocks would get through until
    /// the next update makes its group again. So a list the file lacks stays, as in a restore in the app. Returns the names of those kept.
    private static func keepSubscribedLists(in configuration: inout Configuration, service: any ServiceAPI) async throws -> [String] {
        let restored = Set((configuration.policy.groups ?? []).map(\.id))
        let subscribed: [SubscriptionInfo]
        // A service that has no online lists has nothing to bring back.
        do { subscribed = try await service.subscriptions() } catch AgentClientError.service(.unavailable) { return [] }
        let missing = Set(subscribed.map(\.descriptor.groupID)).subtracting(restored)
        guard !missing.isEmpty else { return [] }
        let current = try await service.completeConfiguration().configuration.policy
        let groups = (current.groups ?? []).filter { missing.contains($0.id) }
        guard !groups.isEmpty else { return [] }
        let kept = Set(groups.map(\.id))
        let profiles = Set(configuration.profiles.map(\.id))
        configuration.policy.groups = (configuration.policy.groups ?? []) + groups.map { fitting($0, profiles) }
        // A rule for a profile that goes with this restore could never apply, and the service refuses it.
        let held = current.rules.filter { $0.groupID.map(kept.contains) == true && $0.profileID.map(profiles.contains) != false }
        // A rule moved into the list after the file was written is also in the file, where it was then. The file's stays.
        let twice = Set(configuration.policy.rules.rules(withIDs: Set(held.map(\.id))).map(\.id))
        configuration.policy.rules.append(contentsOf: held.filter { !twice.contains($0.id) })
        return groups.map { $0.name ?? $0.id }
    }
    /// The list without the profiles that go with the restore. A site allowed in those alone is allowed nowhere now: without any profile it would
    /// be allowed everywhere.
    private static func fitting(_ list: RuleGroup, _ profiles: Set<String>) -> RuleGroup {
        var list = list
        let off = list.disabledInProfiles?.filter(profiles.contains) ?? []
        list.disabledInProfiles = off.isEmpty ? nil : off
        let exceptions = (list.exceptions ?? []).compactMap { exception in
            var exception = exception
            exception.profiles?.removeAll { !profiles.contains($0) }
            return exception.profiles?.isEmpty == true ? nil : exception
        }
        list.exceptions = exceptions.isEmpty ? nil : exceptions
        return list
    }

    static func restore(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        if args.value("password") != nil {
            throw CLIError.unsupported("model and .lsbackup files are not encrypted here, so there is no key to give (--password)")
        }
        let requested = try format(args, allowed: ["auto", "model", "lsbackup"], default: "auto")
        let userMap = try parseUserMap(args.all("map-users"))
        let data = try args.positionals.first.map { try ctx.env.readFile($0) } ?? ctx.env.readStandardInput()
        let chosen = detectFormat(requested, data)
        if chosen == "model", args.flag("strict") { throw CLIError.usage("--strict applies to .lsbackup files") }
        guard
            let prepared = try chosen == "lsbackup"
                ? prepareBackup(data, userMap: userMap, list: args.flag("list-users"), args: args, ctx)
                : prepareModel(data, userMap: userMap, list: args.flag("list-users"), ctx)
        else { return }
        // A file does not switch the filter off. The policy has a switch of its own, which the app never shows and no command sets: left off,
        // every connection gets through while protection reads as on.
        var configuration = prepared.configuration
        if configuration.policy.filterEnabled == false {
            ctx.err("note: the file has the filter switched off in its rules, which is not carried over; 'openconnection pause' switches protection off")
        }
        configuration.policy.filterEnabled = nil

        let service = try ctx.service()
        if userMap.isEmpty { noteRulesOfAnotherUser(configuration, me: service.principal.userID, ctx) }
        let current = try await service.revisions()
        if let expected = args.value("expect-revision") {
            guard let n = UInt64(expected) else { throw CLIError.usage("--expect-revision needs a number") }
            guard n == current.revision else { throw CLIError.failure("the service is at revision \(current.revision), not \(n); nothing changed") }
        }
        let lists = try await keepSubscribedLists(in: &configuration, service: service)
        if !lists.isEmpty {
            ctx.err("note: kept the online lists this Mac is subscribed to that the file does not have: \(lists.joined(separator: ", "))")
        }
        var settingsToWrite: JSONValue?
        if !args.flag("no-settings"), var restored = prepared.settings {
            let live = try await service.settings().data
            let current = live.isEmpty ? JSONValue.object([:]) : try JSONValue.parse(live)
            if prepared.mergeSettings { restored = BackupSettings.members(of: restored, over: current) }
            do { try PreferenceKinds.check(all: restored) } catch {
                throw CLIError.failure("the app could not read the settings of this file: \(error) (--no-settings restores the rest)")
            }
            if prepared.mergeSettings, case .object(let incoming) = restored, case .object(let base) = current {
                restored = .object(base.merging(incoming) { _, new in new })
            }
            keepProgramAccess(of: current, in: &restored, terminalStaysOn: args.flag("preserve-terminal-access"))
            BackupSettings.keepWhatTheAppAloneChanges(of: current, in: &restored)
            // The app cannot read a settings object without its `settings`: other programs' keys do not make one on a service that has none.
            if !prepared.mergeSettings || restored.lookup("settings") != nil { settingsToWrite = restored }
        }
        let summary =
            "\(configuration.policy.rules.count) rules, \((configuration.policy.groups ?? []).count) groups, \(configuration.profiles.count) profiles"
            + (prepared.dropped > 0 ? " (\(prepared.dropped) rules of unmapped users dropped)" : "") + (settingsToWrite != nil ? ", settings" : "")
        if args.flag("dry-run") {
            ctx.out("Dry run: would replace revision \(current.revision) with \(summary) from \(prepared.sourceText).")
            return
        }
        if let path = args.value("backup-current") {
            try await saveCurrent(to: path, service: service, ctx)
        }
        let result = try await service.updateConfiguration(
            ConfigurationChange(expectedRevision: current.revision, operations: [.replaceConfiguration(configuration)]))
        var line = "Restored \(summary); configuration revision \(result.revision)."
        if let settingsToWrite {
            do {
                let revisions = try await service.updateSettings(SettingsChange(expectedRevision: current.settingsRevision, data: settingsToWrite.encoded()))
                line += " Settings revision \(revisions.settingsRevision)."
            } catch {
                ctx.out(line)
                throw CLIError.failure("the configuration was restored but the settings were not: \(Format.describe(error))")
            }
        }
        ctx.out(line)
    }

    /// The vendor daemon copies the current configuration aside before applying a backup. Here the client does it, through the service.
    static func saveCurrent(to path: String, service: any ServiceAPI, _ ctx: CommandContext) async throws {
        let snapshot = try await service.completeConfiguration()
        let settings = try await service.settings()
        let model = ModelFile(
            format: ModelFile.formatName, schema: 1, exportedAt: ctx.env.now(), userID: service.principal.userID,
            revision: snapshot.revision, settingsRevision: settings.revision, activeProfileID: snapshot.activeProfileID,
            effectiveMode: snapshot.effectiveMode, configuration: snapshot.configuration,
            settings: settings.data.isEmpty ? nil : try JSONValue.parse(settings.data))
        try ctx.env.writeFile(path, Data((try Format.json(model) + "\n").utf8), false)
        ctx.err("Saved the current model (revision \(snapshot.revision)) to \(path)")
    }
}
