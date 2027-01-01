import Foundation
import PolicyCore
import PolicyWire

/// `log-traffic --destinations` (which program talked to which server, kept for good) and `erase-history`
/// (history-store-design.md, section 9, answers 2 and 4).
extension LogCommands {
    /// One pair on one line: when it was last seen, program, server, its counters, when it was first seen, its latest rule and address.
    static func line(_ d: TrafficDestinationRow, zone: TimeZone) -> String {
        let counters = "connections=\(d.connections) (\(d.allowed) allowed, \(d.denied) denied)"
        let bytes = Format.amounts(in: d.bytesIn, out: d.bytesOut, wasAllowed: d.allowed > 0)
        return "\(Format.timestamp(unix: d.lastSeen, zone: zone))  \(d.process)  -> \(d.host)  \(counters)  \(bytes)  "
            + "first=\(Format.timestamp(unix: d.firstSeen, zone: zone))  rule=\(d.ruleID ?? "-")" + (d.remoteAddress.map { "  [\($0)]" } ?? "")
            + Format.systemAccount(d.userID)
    }

    /// The pairs the service lists, newest first, read in pages of at most 500. `--begin-date` limits them to pairs last seen since then.
    static func destinations(
        _ args: ParsedArguments, _ ctx: CommandContext, service: any ServiceAPI, filters: Filters, since begin: Date?, json: Bool
    ) async throws {
        try refuse(args, ["rule", "min-bytes", "end-date", "stream", "interval", "count"], for: "--destinations")
        let window = try begin.map { start -> Int64 in
            let seconds = Int64(ctx.env.now().timeIntervalSince(start))
            guard seconds > 0 else { throw CLIError.usage("--begin-date is in the future") }
            guard seconds <= TrafficWindow.maximumSeconds else { throw CLIError.usage("--begin-date is more than 1,000 years back") }
            return seconds
        }
        let limit = try args.value("limit").map { try count($0, "--limit") } ?? 1000
        var pairs: [TrafficDestinationRow] = []
        var offset = 0
        // `--process` and `--host` are applied here, as for connections.
        let sifting = filters.process != nil || filters.host != nil
        while pairs.count < limit {
            let wanted = sifting ? 500 : min(500, limit - pairs.count)
            var query = TrafficDestinationsQuery(sort: .lastSeenDescending, limit: wanted, offset: offset)
            query.windowSeconds = window
            query.outcome = filters.outcome.map(TrafficOutcome.init(rawValue:))
            let page = try await service.trafficDestinations(query)
            offset += page.count
            pairs += page.filter { matches(process: $0.process, host: $0.host, address: $0.remoteAddress, filters) }
            if page.count < wanted { break }
        }
        pairs = Array(pairs.prefix(limit))
        if json {
            ctx.raw(try Format.json(pairs))
        } else if pairs.isEmpty {
            ctx.out("No destinations recorded.")
        } else {
            pairs.forEach { ctx.out(line($0, zone: ctx.env.timeZone)) }
        }
        noteDefaultLimit(args, ctx, reached: pairs.count >= limit, Format.count(limit, "destination"), missing: "older")
    }
}

enum HistoryCommands {
    static let eraseSpec = CommandSpec(
        "erase-history",
        summary:
            "Delete the recorded connection history: connections, charts, destinations, the names they used and the DNS log, and an older destinations file.",
        options: [
            OptionSpec("y", "yes", help: "Confirm the erase. Without it nothing is deleted."),
            OptionSpec("n", "dry-run", help: "Say what would be erased, without erasing."),
            OptionSpec(nil, "include-rule-usage", help: "Also forget each rule's last-used date and count (they are kept by default)."),
            OptionSpec("j", "json", help: "Print the result as JSON.")
        ],
        notes: [
            "The history of every user goes, not only the caller's, and it cannot be undone: the service writes the empty history to disk "
                + "before it answers. Recording goes on afterwards, and the setting that switches it off is not changed.",
            "Which name led to which address stays in the service's memory for up to a day, because the rules for a site need it.",
            "Needs an administrator (a configuration writer), and is allowed from a terminal only when the settings permit it "
                + "(see: openconnection restrictions). This is not secure erasure: earlier copies and backups of the files may still hold the data."
        ])

    static let acceptRollbackSpec = CommandSpec(
        "accept-statistics-rollback", summary: "Keep restored statistics after the service found them older than it recorded.",
        options: [OptionSpec("y", "yes", help: "Confirm. Without it nothing changes.")],
        notes: [
            "Only for a copy you restored yourself: an older copy also appears when someone removes files to hide what was recorded. Whatever was "
                + "recorded after that copy stays lost. Recording starts again from the restored data.",
            "Needs an administrator (a configuration writer), and is allowed from a terminal only when the settings permit it "
                + "(see: openconnection restrictions)."
        ])

    static func acceptRollback(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard args.flag("yes") else { throw CLIError.usage("accept-statistics-rollback keeps the restored statistics; run it again with --yes") }
        let status = try await ctx.service().acceptStatisticsRollback()
        ctx.out("Statistics store: \(status.state.rawValue).")
    }

    static func erase(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let includeRuleUsage = args.flag("include-rule-usage")
        let kept = includeRuleUsage ? "the rule usage too" : "rule usage stays"
        if args.flag("dry-run") {
            ctx.out(
                "Would erase the recorded history of every user (connections, charts, destinations, names, DNS log; \(kept)), and a destinations "
                    + "file an older version left. Nothing was changed.")
            return
        }
        guard args.flag("yes") else {
            throw CLIError.usage(
                "erase-history deletes the recorded history of every user and cannot be undone; run it again with --yes (or --dry-run to see what it does)")
        }
        let result: EraseHistoryResult
        do {
            result = try await ctx.service().eraseHistory(includeRuleUsage: includeRuleUsage)
        } catch {
            // The service refused or is not there, but the file an older version left is this person's and goes all the same.
            _ = try? ctx.env.removeLeftoverDestinations()
            throw error
        }
        let leftovers = try ctx.env.removeLeftoverDestinations()
        if args.flag("json") {
            ctx.raw(try Format.json(result))
            return
        }
        let usage = includeRuleUsage ? "rule usage of \(Format.count(result.ruleUsage, "rule")) erased" : "rule usage kept"
        ctx.out(
            "Erased \(Format.count(result.connections, "connection")) and \(Format.count(result.destinations, "destination")); "
                + "\(usage); statistics generation \(result.generation)."
                + (leftovers.isEmpty ? "" : " Removed an older destinations file: \(leftovers.joined(separator: ", ")).")
        )
    }
}

/// The CSV file an older app kept in the user's Library, `destinations.csv`, and its `destinations.state.json`. Nothing writes them any more.
enum LeftoverDestinations {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("OpenConnection", isDirectory: true)
    }
    /// Removes whichever of the two files is in `folder` (a link itself, never what it points to) and returns their names.
    static func remove(in folder: URL) throws -> [String] {
        var removed: [String] = []
        for name in ["destinations.csv", "destinations.state.json"] {
            let url = folder.appendingPathComponent(name)
            // attributesOfItem does not follow a link, so a link that leads nowhere is found too.
            guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { continue }
            try FileManager.default.removeItem(at: url)
            removed.append(name)
        }
        return removed
    }
}
