import Foundation
import PolicyCore
import PolicyWire

/// The words `policy-file --diff` has for a plan.
struct PolicyFileReport {
    let args: ParsedArguments
    let ctx: CommandContext
    let titles: GroupNames

    func print(_ plan: PolicyFilePlan, _ snapshot: ConfigurationSnapshot) throws {
        let known = snapshot.configuration.profiles + plan.newProfiles
        func names(_ ids: [String]) -> String { ids.map { id in known.first { $0.id == id }?.name ?? id }.joined(separator: ", ") }
        for change in plan.lists {
            let list = change.list
            ctx.line("\(list.source.id) (\(list.source.path)): " + (change.isNew ? "new list" : change.isChange ? "changed" : "no change"))
            PolicyFileCommand.show(change.added.map { "\($0) (line \(list.lines[$0] ?? 0))" }, as: "names added", args, ctx)
            PolicyFileCommand.show(change.removed, as: "names removed", args, ctx)
            PolicyFileCommand.show(PolicyFileCommand.rejected(list), as: "lines rejected", args, ctx)
            if !list.repeatedLines.isEmpty { ctx.line("  \(list.repeatedLines.count) lines repeat a name") }
            if !change.profilesLost.isEmpty { ctx.line("  \(change.isNew ? "Does not apply" : "No longer applies") in: \(names(change.profilesLost))") }
            if !change.profilesGained.isEmpty { ctx.line("  Applies again in: \(names(change.profilesGained))") }
            for exception in change.exceptionsAdded { ctx.line("  Lets through: \(describe(exception, names))") }
            for exception in change.exceptionsRemoved { ctx.line("  No longer lets through: \(describe(exception, names))") }
            if !change.group.enabled { ctx.line("  The list is switched off in OpenConnection and stays off") }
            let off = Set(change.group.disabledDomains ?? []).intersection(list.names).count
            if off > 0 { ctx.line("  \(off) of its names are switched off in OpenConnection and stay off") }
        }
        for group in plan.removedLists { ctx.line("\(titles.title(group.id)): removed, because the policy file does not have it") }
        for profile in plan.newProfiles { ctx.line("New profile: \(profile.name), in mode \(profile.mode.rawValue)") }
        if plan.sharedNames > 0 { ctx.line("\(plan.sharedNames) names are in more than one list of the file.") }
        guard !plan.isEmpty else { return ctx.line("Nothing to change.") }
        ctx.line("All blocklists together:")
        PolicyFileCommand.show(plan.newlyBlocked, as: "names newly blocked", args, ctx)
        PolicyFileCommand.show(plan.newlyUnblocked, as: "names no longer blocked by any list", args, ctx)
        PolicyFileCommand.show(
            plan.partlyUnblocked, as: "names that get through where the lists that still have them are off or have an exception", args, ctx)
        if plan.newlyBlocked.isEmpty, plan.newlyUnblocked.isEmpty, plan.partlyUnblocked.isEmpty { ctx.line("  the same names are blocked as before") }
        let allowed = try plan.allowedNames(in: snapshot.configuration, now: ctx.env.now()).map { "\($0.name) (rule \($0.ruleID))" }
        PolicyFileCommand.show(allowed, as: "names that an allow rule covers too, so they may get through", args, ctx)
    }

    private func describe(_ exception: ListException, _ names: ([String]) -> String) -> String {
        exception.name + (exception.includesSubdomains == true ? " and the names below it" : "") + (exception.profiles.map { " in \(names($0))" } ?? "")
            + (exception.expiresAt.map { " until \(Format.timestamp($0, zone: ctx.env.timeZone))" } ?? "") + " (\(exception.id))"
    }
}
