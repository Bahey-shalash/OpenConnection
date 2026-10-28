import Foundation
import PolicyCore
import PolicyService
import ConnectionHistory

enum LogCommands {
    struct Filters {
        var process: String?, host: String?, outcome: String?, rule: String?
        init(_ args: ParsedArguments) throws {
            process = args.value("process")
            host = args.value("host")
            rule = args.value("rule")
            outcome = args.value("outcome")?.lowercased()
            if let o = outcome, !["allowed", "denied"].contains(o) { throw CLIError.usage("--outcome must be allowed or denied") }
        }
    }
    static let filterOptions = [
        OptionSpec(nil, "process", value: "text", help: "Only connections whose process path contains the text."),
        OptionSpec(nil, "host", value: "text", help: "Only connections whose host name or address contains the text."),
        OptionSpec(nil, "outcome", value: "allowed|denied", help: "Only connections with this outcome."),
        OptionSpec(nil, "rule", value: "rule ID", help: "Only connections decided by this rule.")
    ]

    // MARK: log (decision history)

    static let logSpec = CommandSpec(
        "log", summary: "Print the service's connection history: what was decided for which connection.",
        options: [
            OptionSpec(
                "l", "last", value: "time[m|h|d]", help: "Entries not older than this. Default 10 minutes (a bare number counts minutes; s also works)."),
            OptionSpec("s", "stream", help: "Keep running and print new connections as they appear (stop with Ctrl-C)."),
            OptionSpec("j", "json", help: "Output JSON (one array; with --stream one object per line)."),
            OptionSpec(nil, "interval", value: "seconds", help: "Polling interval for --stream. Default 2."),
            OptionSpec(nil, "count", value: "n", help: "With --stream, stop after n polls.")
        ] + filterOptions,
        notes: [
            "The history is the calling user's own: the service never returns other users' connections here.",
            "There is no framework or debug log to read; the vendor options for frameworks, debug and predicates are not offered."
        ])

    public struct LogEntry: Codable, Equatable {
        public var time: Date, flowID: String, process: String, remote: String, port: UInt16?, host: String?
        public var outcome: String, rule: String?, direction: String, transport: String, bytesSent: UInt64, bytesReceived: UInt64
    }
    static func entry(_ r: ConnectionRecord) -> LogEntry {
        let d = r.descriptor
        return LogEntry(
            time: d.startedAt, flowID: d.flowID, process: d.executablePath, remote: d.remoteAddress, port: d.remotePort,
            host: d.verifiedHostnames.first ?? d.assertedHostname, outcome: d.historicalVerdict.rawValue, rule: d.historicalRuleID,
            direction: d.direction.rawValue, transport: d.transport.rawValue,
            bytesSent: r.latest?.cumulative.sent ?? 0, bytesReceived: r.latest?.cumulative.received ?? 0)
    }
    static func matches(_ e: LogEntry, _ f: Filters) -> Bool {
        if let p = f.process, !e.process.localizedCaseInsensitiveContains(p) { return false }
        if let h = f.host, !((e.host ?? "").localizedCaseInsensitiveContains(h) || e.remote.localizedCaseInsensitiveContains(h)) { return false }
        if let o = f.outcome, e.outcome != o { return false }
        if let r = f.rule, e.rule != r { return false }
        return true
    }
    static func text(_ e: LogEntry, zone: TimeZone) -> String {
        let target = (e.host ?? e.remote) + (e.port.map { ":\($0)" } ?? "")
        return
            "\(Format.timestamp(e.time, zone: zone))  \(e.outcome.padding(toLength: 7, withPad: " ", startingAt: 0))  \(e.process)  "
            + "\(e.transport)\(e.direction == "incoming" ? " <-" : " ->") \(target)"
            + (e.host != nil && e.host != e.remote ? " [\(e.remote)]" : "")
            + "  rule=\(e.rule ?? "-")  sent=\(Format.bytes(e.bytesSent)) recv=\(Format.bytes(e.bytesReceived))"
    }

    static func log(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let filters = try Filters(args)
        let window = try Format.parseDuration(args.value("last") ?? "10m")
        let stream = args.flag("stream")
        let json = args.flag("json")
        let interval = try number(args.value("interval"), default: 2, name: "--interval")
        let maxPolls = try args.value("count").map { try count($0, "--count") }
        let service = try ctx.service()
        var seen = Set<String>()
        var polls = 0
        repeat {
            let snapshot = try await service.history()
            let cutoff = ctx.env.now().addingTimeInterval(-window)
            let entries = snapshot.connections.map(entry).filter { $0.time >= cutoff && matches($0, filters) && !seen.contains($0.flowID) }.sorted {
                $0.time < $1.time
            }
            seen.formUnion(entries.map(\.flowID))
            if json && !stream {
                ctx.out(try Format.json(entries))
            } else if json {
                for e in entries { ctx.out(try Format.json(e, pretty: false)) }
            } else {
                for e in entries { ctx.out(text(e, zone: ctx.env.timeZone)) }
            }
            polls += 1
            if !stream || (maxPolls.map { polls >= $0 } ?? false) { break }
            do { try await ctx.env.sleep(interval) } catch is CancellationError { break }
        } while true
    }

    // MARK: log-traffic

    static let logTrafficSpec = CommandSpec(
        "log-traffic", summary: "Print traffic statistics: connections with bytes in and out, or totals.",
        options: [
            OptionSpec(
                "b", "begin-date", value: "YYYY-MM-DD HH:MM:SS",
                help: "Print connections seen since this local time. Without it only the totals are printed (or the stream, with -s)."),
            OptionSpec("e", "end-date", value: "YYYY-MM-DD HH:MM:SS", help: "Stop at connections last seen before this time. Not with --stream."),
            OptionSpec("s", "stream", help: "Poll and print connections whose traffic changed (stop with Ctrl-C)."),
            OptionSpec("j", "json", help: "Output JSON (with --stream one object per line)."),
            OptionSpec(nil, "top", value: "process|host|domain|rule", help: "Print a ranking by total bytes instead of single connections."),
            OptionSpec(nil, "limit", value: "n", help: "Most rows to print (default 1000, ranking default 10)."),
            OptionSpec(nil, "min-bytes", value: "n", help: "Only connections with at least this many bytes in total."),
            OptionSpec(nil, "interval", value: "seconds", help: "Polling interval for --stream. Default 2."),
            OptionSpec(nil, "count", value: "n", help: "With --stream, stop after n polls.")
        ] + filterOptions,
        notes: ["Statistics are the calling user's own. 'allowed' and 'denied' are the decisions recorded with each connection."])

    static func query(_ args: ParsedArguments, filters f: Filters, since: Date?, until: Date?, limit: Int, offset: Int) throws -> TrafficConnectionsQuery {
        var q = TrafficConnectionsQuery(sort: .firstSeenAscending, limit: limit, offset: offset)
        q.process = f.process
        q.hostContains = f.host
        q.ruleID = f.rule
        q.outcome = f.outcome
        q.seenSince = since.map { Int64($0.timeIntervalSince1970) }
        q.seenUntil = until.map { Int64($0.timeIntervalSince1970) }
        q.minTotalBytes = try args.value("min-bytes").map { try UInt64(count($0, "--min-bytes")) }
        return q
    }
    static func row(_ r: TrafficConnectionRow, zone: TimeZone) -> String {
        let target = (r.host ?? r.remoteAddress ?? "?") + ":\(r.remotePort)"
        return
            "\(Format.timestamp(unix: r.firstSeen, zone: zone))  \(r.outcome.padding(toLength: 7, withPad: " ", startingAt: 0))  \(r.process)  -> "
            + "\(target)  in=\(Format.bytes(r.bytesIn)) out=\(Format.bytes(r.bytesOut))  " + "rule=\(r.ruleID ?? "-")\(r.closedAt == nil ? "  (open)" : "")"
    }

    static func logTraffic(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let filters = try Filters(args)
        let zone = ctx.env.timeZone
        let json = args.flag("json")
        let stream = args.flag("stream")
        if stream && args.value("end-date") != nil { throw CLIError.usage("--stream and --end-date exclude each other") }
        let begin = try args.value("begin-date").map { try Format.parseDate($0, zone: zone) }
        let end = try args.value("end-date").map { try Format.parseDate($0, zone: zone) }
        if let begin, let end, end < begin { throw CLIError.usage("--end-date is before --begin-date") }
        let service = try ctx.service()

        if let dimension = args.value("top") {
            guard let dim = TrafficDimension(rawValue: dimension), [.process, .host, .domain, .rule].contains(dim) else {
                throw CLIError.usage("--top must be process, host, domain or rule")
            }
            let limit = try args.value("limit").map { try count($0, "--limit") } ?? 10
            let window = begin.map { Int64(ctx.env.now().timeIntervalSince($0)) }
            guard window == nil || window! > 0 else { throw CLIError.usage("--begin-date is in the future") }
            let ranks = try await service.trafficTop(TrafficTopQuery(dimension: dim, windowSeconds: window, metric: .totalBytes, limit: limit))
            if json {
                ctx.out(try Format.json(ranks))
            } else if ranks.isEmpty {
                ctx.out("No traffic recorded.")
            } else {
                ctx.out(
                    Format.table(
                        [dimension.uppercased(), "IN", "OUT", "CONNECTIONS", "ALLOWED", "DENIED"],
                        ranks.map {
                            [
                                $0.name, Format.bytes($0.totals.bytesIn), Format.bytes($0.totals.bytesOut), String($0.totals.connections),
                                String($0.totals.allowed), String($0.totals.denied)
                            ]
                        }))
            }
            return
        }
        if begin == nil && !stream {
            let o = try await service.trafficOverview()
            if json {
                ctx.out(try Format.json(o))
                return
            }
            ctx.out(
                "Totals: in \(Format.bytes(o.all.bytesIn)), out \(Format.bytes(o.all.bytesOut)), \(o.all.connections) connections "
                    + "(\(o.all.allowed) allowed, \(o.all.denied) denied), \(o.activeConnections) active"
            )
            ctx.out("Hidden: in \(Format.bytes(o.hidden.bytesIn)), out \(Format.bytes(o.hidden.bytesOut))")
            ctx.err("Use --begin-date to list connections, --top for a ranking, or --stream to follow.")
            return
        }
        let limit = try args.value("limit").map { try count($0, "--limit") } ?? 1000
        if !stream {
            var rows: [TrafficConnectionRow] = []
            while rows.count < limit {
                let page = try await service.trafficConnections(
                    query(args, filters: filters, since: begin, until: end, limit: min(500, limit - rows.count), offset: rows.count))
                rows += page
                if page.count < min(500, limit - (rows.count - page.count)) || page.isEmpty { break }
            }
            if json { ctx.out(try Format.json(rows)) } else { rows.forEach { ctx.out(row($0, zone: zone)) } }
            return
        }
        let interval = try number(args.value("interval"), default: 2, name: "--interval")
        let maxPolls = try args.value("count").map { try count($0, "--count") }
        var known: [String: UInt64] = [:]
        var polls = 0
        repeat {
            let page = try await service.trafficConnections(
                query(args, filters: filters, since: begin ?? ctx.env.now().addingTimeInterval(-60), until: nil, limit: min(500, limit), offset: 0))
            for r in page {
                let total = r.bytesIn &+ r.bytesOut &+ (r.closedAt == nil ? 0 : 1)
                if known[r.connectionID] == total { continue }
                known[r.connectionID] = total
                if json { ctx.out(try Format.json(r, pretty: false)) } else { ctx.out(row(r, zone: zone)) }
            }
            polls += 1
            if maxPolls.map({ polls >= $0 }) ?? false { break }
            do { try await ctx.env.sleep(interval) } catch is CancellationError { break }
        } while true
    }

    static func number(_ text: String?, default value: Double, name: String) throws -> Double {
        guard let text else { return value }
        guard let n = Double(text), n.isFinite, n >= 0.1, n <= 3600 else { throw CLIError.usage("\(name) needs seconds between 0.1 and 3600") }
        return n
    }
    static func count(_ text: String, _ name: String) throws -> Int {
        guard let n = Int(text), n >= 1, n <= 1_000_000 else { throw CLIError.usage("\(name) needs a whole number of at least 1") }
        return n
    }
}
