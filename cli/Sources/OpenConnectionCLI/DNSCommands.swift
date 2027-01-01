import Foundation
import PolicyWire

/// `dns-log`: the DNS proxy's recent queries and the dashboard numbers, from the service's in-memory buffer (nothing is stored anywhere).
/// No vendor equivalent on the command line; the vendor shows the same data in its DNS Encryption dashboard and log windows.
enum DNSCommands {
    static let spec = CommandSpec(
        "dns-log", summary: "Print recent DNS queries handled by the DNS proxy, or the dashboard metrics.",
        options: [
            OptionSpec("n", "limit", value: "count", help: "At most this many entries (1 to 1000). Default 100."),
            OptionSpec("s", "stream", help: "Keep running and print new entries as they arrive (stop with Ctrl-C)."),
            OptionSpec("e", "errors", help: "Only entries that failed (timeout, SERVFAIL, no resolver, refused, malformed, dropped)."),
            OptionSpec("m", "metrics", help: "Print the dashboard metrics (summary and resolver cards) instead of the log."),
            OptionSpec("j", "json", help: "Output JSON (with --stream one object per line)."),
            OptionSpec(nil, "name", value: "text", help: "Only queries whose name contains the text."),
            OptionSpec(nil, "process", value: "text", help: "Only queries made by a process whose path contains the text."),
            OptionSpec(
                nil, "resolver", value: "text",
                help: "Only queries answered by a resolver whose address, protocol or role (primary, secondary, exception) contains the text."),
            OptionSpec(nil, "outcome", value: "kind", help: "Only this outcome: \(DNSLogOutcome.allCases.map(\.rawValue).joined(separator: ", "))."),
            OptionSpec(nil, "last", value: "time[s|m|h]", help: "Only entries not older than this."),
            OptionSpec(
                nil, "all-users",
                help: "Include other users' queries. Administrator only, and only while the setting to hide connections from other users is off."),
            OptionSpec(nil, "interval", value: "seconds", help: "Polling interval for --stream. Default 1."),
            OptionSpec(nil, "count", value: "n", help: "With --stream, stop after n polls.")
        ],
        notes: [
            "The service keeps the last 2000 entries in memory and records them only while somebody is watching: asking for the log switches "
                + "recording on for about two minutes, --stream keeps it on. Entries made before that are not available. A restart of the service "
                + "empties everything.",
            "Without --all-users you see your own queries only; an administrator also sees those of root and the service accounts, marked user=<id>."
        ])

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        if args.flag("metrics") {
            let logOnly = ["stream", "limit", "errors", "name", "process", "resolver", "outcome", "last", "all-users", "interval", "count"]
            try LogCommands.refuse(args, logOnly, for: "--metrics")
        } else if !args.flag("stream") {
            try LogCommands.refuse(args, ["interval", "count"], for: "a listing without --stream")
        }
        let service = try ctx.service()
        let json = args.flag("json")
        if args.flag("metrics") {
            let snapshot = try await service.dnsMetrics()
            if json {
                ctx.raw(try Format.json(snapshot))
                return
            }
            ctx.raw(metricsText(snapshot, zone: ctx.env.timeZone))
            return
        }
        var filter = DNSLogFilter()
        filter.nameContains = args.value("name")
        filter.processContains = args.value("process")
        filter.resolverContains = args.value("resolver")
        if let kind = args.value("outcome") {
            guard let outcome = DNSLogOutcome(rawValue: kind) else {
                throw CLIError.usage("--outcome must be one of: \(DNSLogOutcome.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            filter.outcome = outcome
        }
        if args.flag("errors") { filter.errorsOnly = true }
        if args.flag("all-users") { filter.includeOtherUsers = true }
        if let last = args.value("last") { filter.since = ctx.env.now().addingTimeInterval(-(try Format.parseDuration(last))) }
        var limit = 100
        if let text = args.value("limit") {
            guard let n = Int(text), (1...1000).contains(n) else { throw CLIError.usage("--limit needs a whole number from 1 to 1000") }
            limit = n
        }
        let stream = args.flag("stream")
        let interval = try LogCommands.number(args.value("interval"), default: 1, name: "--interval")
        let maxPolls = try args.value("count").map { try LogCommands.count($0, "--count") }
        var polls = 0
        var printed = 0
        var warnedGap = false
        repeat {
            let result = try await service.dnsLog(filter, limit: limit)
            if json && !stream {
                ctx.raw(try Format.json(result.entries))
            } else {
                for entry in result.entries {
                    if json { ctx.raw(try Format.json(entry, pretty: false)) } else { ctx.out(text(entry, zone: ctx.env.timeZone)) }
                }
            }
            printed += result.entries.count
            if result.missed > 0, !warnedGap {
                let lost = Format.count(result.missed, "entry", "entries")
                ctx.err("note: \(lost) dropped from the service's buffer before anyone read \(result.missed == 1 ? "it" : "them")")
                warnedGap = true
            }
            // Follow from here on. A full page after a cursor is the oldest part of what is new, so the next one starts at its end;
            // otherwise only what is newer than the last entry the service has handed out is left.
            let more = stream && filter.afterSequence != nil && result.entries.count == limit
            filter.afterSequence = more ? result.entries.last?.sequence : result.lastSequence
            filter.since = nil
            if more { continue }
            polls += 1
            if printed == 0, polls == 1 {
                // Without the proxy nothing is recorded, however often one asks or however long one follows.
                if try await service.filterVerification().dnsProxyConnected == false {
                    ctx.err("No entries. The DNS proxy is not connected, so no DNS queries are recorded.")
                } else if !stream {
                    ctx.err(
                        "No entries. The service records DNS queries only while somebody watches; this request switched recording on for about two "
                            + "minutes. Run it again, or use --stream."
                    )
                }
            }
            if !stream { break }
            if ctx.env.stdout.failure != nil || (maxPolls.map { polls >= $0 } ?? false) { break }
            do { try await ctx.env.sleep(interval) } catch is CancellationError { break }
        } while true
    }

    static func text(_ e: DNSLogEntry, zone: TimeZone) -> String {
        var line =
            "\(Format.timestamp(e.time, zone: zone))  \(e.outcome.rawValue.padding(toLength: 13, withPad: " ", startingAt: 0))  "
            + "\(e.queryType.padding(toLength: 5, withPad: " ", startingAt: 0)) \(e.name)"
        if let resolver = e.resolver {
            line +=
                "  -> \(resolver)"
                + (e.dnsProtocol.map { " (\($0.rawValue)\(e.usedSecondary ? ", secondary" : e.resolverRole == .exception ? ", exception" : ""))" } ?? "")
        }
        if let ms = e.latencyMilliseconds { line += "  \(String(format: "%.0f", ms)) ms" }
        if let answers = e.answerSummary { line += "  \(answers)" } else if let message = e.message { line += "  \(message)" }
        if let rule = e.ruleID { line += "  blocked by \(e.groupID.map { "\($0) / " } ?? "")\(rule)" }
        if let process = e.process { line += "  [\((process as NSString).lastPathComponent)]" }
        return line + Format.systemAccount(e.userID)
    }

    /// Whole percent. 100% and 0% mean all and none, as on the app's DNS page: rounding must not say either of a server that is close to it.
    static func successRate(_ succeeded: Int, of completed: Int) -> String {
        guard completed > 0 else { return "-" }
        let percent = Int((100 * Double(succeeded) / Double(completed)).rounded())
        return "\(succeeded == completed || succeeded == 0 ? percent : min(max(percent, 1), 99))%"
    }
    static func metricsText(_ snapshot: DNSMetricsSnapshot, zone: TimeZone) -> String {
        guard let report = snapshot.report else { return "No metrics yet: the DNS proxy has not reported to the service." }
        var lines: [String] = []
        if snapshot.stale { lines.append("(stale: the last report is older than \(30) seconds; the DNS proxy may have stopped)") }
        let s = report.summaryMetrics
        lines.append("System summary (last \(s.windowSeconds / 60) minutes)")
        lines.append(
            "  queries \(s.queryCount), answered \(s.answeredCount), failed \(s.failureCount), refused \(s.refusedCount), format errors "
                + "\(s.formatErrorCount), not implemented \(s.notImplementedCount), dropped \(s.droppedCount), truncated \(s.truncatedCount), aborted "
                + "\(s.abortionCount), running \(s.runningCount)"
        )
        if let blocked = s.blockedCount { lines.append("  blocked by rules \(blocked)") }
        lines.append("  routes: base \(s.baseRouteCount), profile \(s.profileRouteCount), exception \(s.exceptionRouteCount)")
        if !s.queriesByProtocol.isEmpty {
            lines.append("  by protocol: " + s.queriesByProtocol.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        if let avg = s.averageResponseTime { lines.append("  average response time \(String(format: "%.0f", avg * 1000)) ms") }
        for (title, card) in [
            ("Primary resolver", report.primaryResolverMetrics), ("Secondary resolver", report.secondaryResolverMetrics),
            ("Exception resolver", report.exceptionResolverMetrics)
        ] {
            guard let m = card else { continue }
            lines.append("")
            lines.append("\(title): \(m.endpoint ?? "unknown")\(m.dnsProtocol.map { " (\($0.rawValue))" } ?? "")")
            let rate = successRate(m.successCount, of: m.completionCount)
            lines.append(
                "  completed \(m.completionCount), succeeded \(m.successCount) (\(rate)), failed \(m.failureCount), aborted \(m.abortionCount)"
                    + (m.secondaryUsageCount > 0 ? ", secondary used \(m.secondaryUsageCount)" : ""))
            if let avg = m.averageResponseTime {
                lines.append(
                    "  response time: average \(String(format: "%.0f", avg * 1000)) ms"
                        + (m.maximumResponseTime.map { ", maximum \(String(format: "%.0f", $0 * 1000)) ms" } ?? ""))
            }
            if let last = m.lastCompletionDate { lines.append("  last lookup \(Format.timestamp(last, zone: zone))") }
            if let error = m.lastError { lines.append("  last failure: \(error)" + (m.lastErrorDate.map { " at \(Format.timestamp($0, zone: zone))" } ?? "")) }
            if m.consecutiveOutcomeCount > 0, let ok = m.lastOutcomeSucceeded {
                lines.append("  \(Format.count(m.consecutiveOutcomeCount, ok ? "success" : "failure", ok ? "successes" : "failures")) in a row")
            }
            if let http = m.transportMetrics?.httpVersion { lines.append("  HTTP version \(http)") }
        }
        return lines.map(Format.printable).joined(separator: "\n")
    }
}
