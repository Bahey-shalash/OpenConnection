import Foundation
import PolicyCore
import PolicyWire

enum ManagementCommands {
    // MARK: profile

    static let profileSpec = CommandSpec(
        "profile", summary: "List, activate or deactivate profiles.",
        options: [
            OptionSpec("a", "activate", value: "profile name", help: "Activate the profile (its name or ID)."),
            OptionSpec("d", "deactivate-all", help: "Deactivate all profiles."),
            OptionSpec("j", "json", help: "List as JSON.")
        ],
        notes: ["Without options the profiles are listed; the active one is marked with *."])
    static func profile(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        if args.value("activate") != nil && args.flag("deactivate-all") { throw CLIError.usage("--activate and --deactivate-all exclude each other") }
        if let name = args.value("activate") {
            let snapshot = try await service.configuration(includeBlocklistRules: false)
            let chosen = try match(name, in: snapshot.configuration.profiles.map { ($0.id, $0.name) }, what: "profile")
            let state = try await service.setActiveProfile(chosen)
            ctx.out("Activated profile \(label(chosen, snapshot.configuration.profiles))\(state.persisted ? "" : " (not saved: it will be lost at restart)")")
        } else if args.flag("deactivate-all") {
            let state = try await service.setActiveProfile(nil)
            ctx.out("Deactivated all profiles\(state.persisted ? "" : " (not saved: it will be lost at restart)")")
        } else {
            let snapshot = try await service.configuration(includeBlocklistRules: false)
            let active = try await service.activeProfile()
            let profiles = snapshot.configuration.profiles
            if args.flag("json") {
                struct Row: Codable {
                    var id: String
                    var name: String
                    var mode: OperationMode
                    var priority: Int
                    var active: Bool
                }
                ctx.raw(
                    try Format.json(profiles.map { Row(id: $0.id, name: $0.name, mode: $0.mode, priority: $0.priority, active: $0.id == active.profileID) }))
            } else if profiles.isEmpty {
                ctx.out("No profiles defined.")
            } else {
                ctx.raw(
                    Format.table(
                        ["", "ID", "NAME", "MODE", "PRIORITY"],
                        profiles.map {
                            [$0.id == active.profileID ? "*" : " ", $0.id, $0.name, $0.mode.rawValue, String($0.priority)]
                        }))
            }
        }
    }
    static func label(_ id: String, _ profiles: [Profile]) -> String { profiles.first { $0.id == id }.map { "\($0.name) (\($0.id))" } ?? id }

    /// Finds one item by exact ID, then by case-insensitive name. More than one name match is an error.
    static func match(_ query: String, in items: [(id: String, name: String?)], what: String) throws -> String {
        if let exact = items.first(where: { $0.id == query }) { return exact.id }
        let byName = items.filter { $0.name?.caseInsensitiveCompare(query) == .orderedSame }
        if byName.count == 1 { return byName[0].id }
        if byName.count > 1 { throw CLIError.failure("\(byName.count) \(what)s are named '\(query)'; use the ID: " + byName.map(\.id).joined(separator: ", ")) }
        throw CLIError.failure("no \(what) named '\(query)'")
    }

    static func scheduleSeconds(_ name: String) throws -> Double {
        switch name.lowercased() {
        case "manual": return 0
        case "weekly": return 604_800
        case "monthly": return 2_592_000
        default: throw CLIError.usage("--schedule takes manual, weekly or monthly")
        }
    }
    static func scheduleName(_ seconds: Double) -> String {
        switch seconds {
        case 0: "only when asked"
        case 604_800: "weekly"
        case 2_592_000: "monthly"
        default: "every \(Int(seconds / 3600)) hours"
        }
    }

    // MARK: rulegroup

    static let ruleGroupSpec = CommandSpec(
        "rulegroup", summary: "List rule groups and blocklists, or enable and disable them.",
        options: [
            OptionSpec("e", "enable", value: "group name", repeatable: true, help: "Enable the rule group or blocklist (name or ID)."),
            OptionSpec("d", "disable", value: "group name", repeatable: true, help: "Disable the rule group or blocklist (name or ID)."),
            OptionSpec(
                nil, "profile", value: "profile name", help: "With -e/-d: switch the group on or off in this profile only (it keeps applying in the others)."),
            OptionSpec("j", "json", help: "List as JSON.")
        ],
        notes: [
            "Without options the groups are listed. All -e and -d changes go to the service in one request: if one name is unknown or the revision "
                + "moved, nothing changes.",
            "Example: 'rulegroup --profile Work -d \"Telemetry · Microsoft Telemetry\"' lets Microsoft telemetry through while Work is active."
        ])
    static func ruleGroup(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: false)
        let groups = snapshot.configuration.policy.groups ?? []
        let names = try await GroupNames.load(from: service, for: groups)
        let enable = args.all("enable")
        let disable = args.all("disable")
        if enable.isEmpty && disable.isEmpty {
            if args.value("profile") != nil { throw CLIError.usage("--profile needs -e or -d") }
            let present = snapshot.configuration.policy.rules.countsByGroup
            func count(_ g: RuleGroup) -> Int { (present[g.id] ?? 0) + (snapshot.omittedRuleCounts[g.id] ?? 0) }
            if args.flag("json") {
                struct Row: Codable {
                    var id: String
                    var name: String?
                    var kind: String
                    var enabled: Bool
                    var rules: Int
                    var disabledInProfiles: [String]?
                }
                ctx.raw(
                    try Format.json(
                        groups.map {
                            Row(
                                id: $0.id, name: names[$0.id], kind: $0.isBlocklist ? "blocklist" : "rule group", enabled: $0.enabled, rules: count($0),
                                disabledInProfiles: $0.disabledInProfiles)
                        }))
            } else if groups.isEmpty {
                ctx.out("No rule groups.")
            } else {
                let profileNames = Dictionary(snapshot.configuration.profiles.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
                ctx.raw(
                    Format.table(
                        ["STATE", "KIND", "ID", "NAME", "RULES", "OFF IN"],
                        groups.map {
                            [
                                $0.enabled ? "enabled" : "disabled", $0.isBlocklist ? "blocklist" : "group", $0.id, names[$0.id] ?? "", String(count($0)),
                                ($0.disabledInProfiles ?? []).map { profileNames[$0] ?? $0 }.joined(separator: ", ")
                            ]
                        }))
            }
            return
        }
        var wanted: [String: Bool] = [:]
        for (queries, state) in [(enable, true), (disable, false)] {
            for name in queries {
                let id = try match(name, in: groups.map { ($0.id, names[$0.id]) }, what: "rule group")
                if let previous = wanted[id], previous != state { throw CLIError.usage("'\(name)' is both enabled and disabled") }
                wanted[id] = state
            }
        }
        var operations: [ConfigurationOperation] = []
        var lines: [String] = []
        if let profileName = args.value("profile") {
            let profileID = try match(profileName, in: snapshot.configuration.profiles.map { ($0.id, Optional($0.name)) }, what: "profile")
            for id in wanted.keys.sorted() {
                guard var group = groups.first(where: { $0.id == id }) else { continue }
                let title = names.title(id)
                var off = Set(group.disabledInProfiles ?? [])
                let applies = wanted[id]!
                // Switched off as a whole it applies nowhere, whatever a profile says.
                let note = applies && !group.enabled ? ", but it is disabled as a whole: rulegroup -e switches it on" : ""
                if applies == !off.contains(profileID) {
                    let state = applies ? group.enabled ? "already applies" : "is not off" : "already is off"
                    lines.append("\(title) \(state) in \(profileName)\(note)")
                    continue
                }
                if applies { off.remove(profileID) } else { off.insert(profileID) }
                group.disabledInProfiles = off.isEmpty ? nil : off.sorted()
                operations.append(.upsertGroup(group))
                let done = applies ? group.enabled ? "applies again" : "is not off any more" : "is off"
                lines.append("\(title) \(done) in \(profileName)\(note)")
            }
            if !operations.isEmpty {
                _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: snapshot.revision, operations: operations))
            }
            lines.forEach { ctx.out($0) }
            return
        }
        for id in wanted.keys.sorted() {
            guard var group = groups.first(where: { $0.id == id }) else { continue }
            let title = names.title(id)
            if group.enabled == wanted[id]! {
                lines.append("\(title) is already \(group.enabled ? "enabled" : "disabled")")
                continue
            }
            group.enabled = wanted[id]!
            operations.append(.upsertGroup(group))
            lines.append("\(group.enabled ? "Enabled" : "Disabled") \(title)")
        }
        if !operations.isEmpty { _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: snapshot.revision, operations: operations)) }
        lines.forEach { ctx.out($0) }
    }

    // MARK: update-rule-groups

    static let updateSpec = CommandSpec(
        "update-rule-groups", summary: "Update the online rule-group lists now.",
        options: [
            OptionSpec("a", "apple-apps", help: "Update only online lists whose ID or group starts with 'apple'."),
            OptionSpec("t", "third-party-apps", help: "Update only the other (non-Apple) online rule-group lists."),
            OptionSpec("b", "blocklists", help: "Also update online blocklists."),
            OptionSpec(nil, "force", help: "Ignore the schedule and cache validators."),
            OptionSpec(
                nil, "schedule", value: "manual|weekly|monthly",
                help: "Set how often the selected lists are fetched instead of updating them. 'manual': only when asked.")
        ],
        positionals: [PositionalSpec("list", variadic: true)],
        notes: [
            "This stack has no 'factory rule groups for installed apps'. The nearest equivalent is the service's online lists; this command asks "
                + "the service to update the active online lists now (exit 1 if any update fails).",
            "Selecting -a and -t together selects both. Naming lists (ID, or the name or ID of their group) selects exactly those, blocklists included.",
            "Example: 'update-rule-groups --schedule monthly \"Peter Lowe\"' fetches that list once a month; '--schedule manual' only on request."
        ])
    static func updateRuleGroups(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let schedule = try args.value("schedule").map(Self.scheduleSeconds)
        if schedule != nil && args.flag("force") { throw CLIError.usage("--force goes with an update, not with --schedule") }
        let lists = try await service.subscriptions()
        if let copy = try await service.subscriptionStoreStatus().unreadableCopy {
            ctx.out("The list of online lists could not be read and was kept as \(copy); add the lists again to keep them up to date.")
        }
        let all = lists.filter { $0.descriptor.active || schedule != nil }
        func isApple(_ s: SubscriptionInfo) -> Bool { s.descriptor.id.lowercased().hasPrefix("apple") || s.descriptor.groupID.lowercased().hasPrefix("apple") }
        let apple = args.flag("apple-apps")
        let third = args.flag("third-party-apps")
        var selected = all.filter { info in
            if info.descriptor.kind == .blocklist && !args.flag("blocklists") { return false }
            if apple == third { return true }
            return apple ? isApple(info) : !isApple(info)
        }
        let groups = try await service.configuration(includeBlocklistRules: false).configuration.policy.groups ?? []
        let names = try await GroupNames.load(from: service, for: groups)
        func title(_ info: SubscriptionInfo) -> String { names[info.descriptor.groupID] ?? info.descriptor.id }
        if !args.positionals.isEmpty {
            let byGroup = all.map { (id: $0.descriptor.groupID, name: names[$0.descriptor.groupID]) }
            let wanted = try Set(
                args.positionals.map { query in
                    if let list = all.first(where: { $0.descriptor.id == query }) { return list.descriptor.id }
                    let group = try match(query, in: byGroup, what: "online list")
                    return all.first { $0.descriptor.groupID == group }!.descriptor.id
                })
            selected = all.filter { wanted.contains($0.descriptor.id) }
        }
        if selected.isEmpty {
            ctx.out("No matching active online lists.")
            return
        }
        if let schedule {
            for info in selected {
                _ = try await service.setSubscriptionSchedule(id: info.descriptor.id, seconds: schedule)
                ctx.out("\(title(info)): \(Self.scheduleName(schedule))")
            }
            return
        }
        var failed = 0
        for info in selected {
            do {
                let r = try await service.updateSubscription(id: info.descriptor.id, force: args.flag("force"))
                if r.outcome == .failed || r.applyError != nil { failed += 1 }
                ctx.out(
                    "\(title(info)): " + "\(r.outcome.rawValue)\(r.detail.map { " - \($0)" } ?? "")"
                        + "\(r.applied ? ", applied (revision \(r.revision.map(String.init) ?? "?"))" : "")"
                        + "\(r.applyError.map { ", not applied: \($0)" } ?? "")"
                )
            } catch {
                failed += 1
                ctx.out("\(title(info)): failed - \(Format.describe(error))")
            }
        }
        if failed > 0 { throw CLIError.failure("\(failed) of \(Format.count(selected.count, "update")) failed") }
    }
}
