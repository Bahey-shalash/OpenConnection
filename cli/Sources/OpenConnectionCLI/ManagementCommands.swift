import Foundation
import PolicyCore
import PolicyService

enum ManagementCommands {
    // MARK: profile

    static let profileSpec = CommandSpec("profile", summary: "List, activate or deactivate profiles.",
        options: [OptionSpec("a", "activate", value: "profile name", help: "Activate the profile (its name or ID)."),
                  OptionSpec("d", "deactivate-all", help: "Deactivate all profiles."),
                  OptionSpec("j", "json", help: "List as JSON.")],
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
                struct Row: Codable { var id: String; var name: String; var mode: OperationMode; var priority: Int; var active: Bool }
                ctx.out(try Format.json(profiles.map { Row(id: $0.id, name: $0.name, mode: $0.mode, priority: $0.priority, active: $0.id == active.profileID) }))
            } else if profiles.isEmpty { ctx.out("No profiles defined.") }
            else {
                ctx.out(Format.table(["", "ID", "NAME", "MODE", "PRIORITY"], profiles.map {
                    [$0.id == active.profileID ? "*" : " ", $0.id, $0.name, $0.mode.rawValue, String($0.priority)] }))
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

    // MARK: rulegroup

    static let ruleGroupSpec = CommandSpec("rulegroup", summary: "List rule groups and blocklists, or enable and disable them.",
        options: [OptionSpec("e", "enable", value: "group name", repeatable: true, help: "Enable the rule group or blocklist (name or ID)."),
                  OptionSpec("d", "disable", value: "group name", repeatable: true, help: "Disable the rule group or blocklist (name or ID)."),
                  OptionSpec(nil, "profile", value: "profile name", help: "With -e/-d: switch the group on or off in this profile only (it keeps applying in the others)."),
                  OptionSpec("j", "json", help: "List as JSON.")],
        notes: ["Without options the groups are listed. All -e and -d changes go to the service in one request: if one name is unknown or the revision moved, nothing changes.",
                "Example: 'rulegroup --profile Work -d \"Telemetry · Microsoft Telemetry\"' lets Microsoft telemetry through while Work is active."])
    static func ruleGroup(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let snapshot = try await service.configuration(includeBlocklistRules: false)
        let groups = snapshot.configuration.policy.groups ?? []
        let enable = args.all("enable"), disable = args.all("disable")
        if enable.isEmpty && disable.isEmpty {
            func count(_ g: RuleGroup) -> Int { snapshot.configuration.policy.rules.filter { $0.groupID == g.id }.count + (snapshot.omittedRuleCounts[g.id] ?? 0) }
            if args.flag("json") {
                struct Row: Codable { var id: String; var name: String?; var kind: String; var enabled: Bool; var rules: Int; var disabledInProfiles: [String]? }
                ctx.out(try Format.json(groups.map { Row(id: $0.id, name: $0.name, kind: $0.isBlocklist ? "blocklist" : "rule group", enabled: $0.enabled, rules: count($0), disabledInProfiles: $0.disabledInProfiles) }))
            } else if groups.isEmpty { ctx.out("No rule groups.") }
            else {
                let profileNames = Dictionary(snapshot.configuration.profiles.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
                ctx.out(Format.table(["STATE", "KIND", "ID", "NAME", "RULES", "OFF IN"], groups.map {
                    [$0.enabled ? "enabled" : "disabled", $0.isBlocklist ? "blocklist" : "group", $0.id, $0.name ?? "", String(count($0)),
                     ($0.disabledInProfiles ?? []).map { profileNames[$0] ?? $0 }.joined(separator: ", ")] }))
            }
            return
        }
        var wanted: [String: Bool] = [:]
        for (names, state) in [(enable, true), (disable, false)] {
            for name in names {
                let id = try match(name, in: groups.map { ($0.id, $0.name) }, what: "rule group")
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
                let title = group.name ?? group.id
                var off = Set(group.disabledInProfiles ?? [])
                let applies = wanted[id]!
                if applies == !off.contains(profileID) { lines.append("\(title) already \(applies ? "applies" : "is off") in \(profileName)"); continue }
                if applies { off.remove(profileID) } else { off.insert(profileID) }
                group.disabledInProfiles = off.isEmpty ? nil : off.sorted()
                operations.append(.upsertGroup(group)); lines.append("\(title) \(applies ? "applies again" : "is off") in \(profileName)")
            }
            if !operations.isEmpty { _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: snapshot.revision, operations: operations)) }
            lines.forEach { ctx.out($0) }
            return
        }
        for id in wanted.keys.sorted() {
            guard var group = groups.first(where: { $0.id == id }) else { continue }
            let title = group.name ?? group.id
            if group.enabled == wanted[id]! { lines.append("\(title) is already \(group.enabled ? "enabled" : "disabled")"); continue }
            group.enabled = wanted[id]!
            operations.append(.upsertGroup(group)); lines.append("\(group.enabled ? "Enabled" : "Disabled") \(title)")
        }
        if !operations.isEmpty { _ = try await service.updateConfiguration(ConfigurationChange(expectedRevision: snapshot.revision, operations: operations)) }
        lines.forEach { ctx.out($0) }
    }

    // MARK: update-rule-groups

    static let updateSpec = CommandSpec("update-rule-groups", summary: "Update subscribed rule groups now.",
        options: [OptionSpec("a", "apple-apps", help: "Update only subscriptions whose ID or group starts with 'apple'."),
                  OptionSpec("t", "third-party-apps", help: "Update only the other (non-Apple) rule-group subscriptions."),
                  OptionSpec("b", "blocklists", help: "Also update blocklist subscriptions."),
                  OptionSpec(nil, "force", help: "Ignore the schedule and cache validators.")],
        notes: ["This stack has no 'factory rule groups for installed apps'. The nearest equivalent is the service's subscription list; this command asks the service to update the active subscriptions now (exit 1 if any update fails).",
                "Selecting -a and -t together selects both."])
    static func updateRuleGroups(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let all = try await service.subscriptions().filter { $0.descriptor.active }
        func isApple(_ s: SubscriptionInfo) -> Bool { s.descriptor.id.lowercased().hasPrefix("apple") || s.descriptor.groupID.lowercased().hasPrefix("apple") }
        let apple = args.flag("apple-apps"), third = args.flag("third-party-apps")
        let selected = all.filter { info in
            if info.descriptor.kind == .blocklist && !args.flag("blocklists") { return false }
            if apple == third { return true }
            return apple ? isApple(info) : !isApple(info)
        }
        if selected.isEmpty { ctx.out("No matching active subscriptions."); return }
        var failed = 0
        for info in selected {
            do {
                let r = try await service.updateSubscription(id: info.descriptor.id, force: args.flag("force"))
                if r.outcome == "failed" || r.applyError != nil { failed += 1 }
                ctx.out("\(info.descriptor.id): \(r.outcome)\(r.detail.map { " - \($0)" } ?? "")\(r.applied ? ", applied (revision \(r.revision.map(String.init) ?? "?"))" : "")\(r.applyError.map { ", not applied: \($0)" } ?? "")")
            } catch {
                failed += 1; ctx.out("\(info.descriptor.id): failed - \(Format.describe(error))")
            }
        }
        if failed > 0 { throw CLIError.failure("\(failed) of \(selected.count) updates failed") }
    }
}
