import Foundation
import PolicyCore
import PolicyWire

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
        OptionSpec(nil, "process", value: "text", help: "Only connections whose process path, or that of the tool it ran, contains the text."),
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
            "The history is the calling user's own. An administrator also gets the connections of root and the service accounts, marked user=<id>; "
                + "the connections of other people are never returned here.",
            "There is no framework or debug log to read; the vendor options for frameworks, debug and predicates are not offered."
        ])

    public struct LogEntry: Codable, Equatable {
        public var time: Date, flowID: String, process: String, remote: String, port: UInt16?, host: String?
        public var outcome: String, rule: String?, direction: String, transport: String, bytesSent: UInt64, bytesReceived: UInt64, user: UInt32
        /// The name the program gave, which nothing confirms.
        public var reportedHost: String?
        /// The tool that opened the connection for the program, such as one run in a terminal.
        public var via: String?
    }
    static func entry(_ r: TrafficConnectionRow) -> LogEntry {
        LogEntry(
            time: Date(timeIntervalSince1970: TimeInterval(r.firstSeen)), flowID: r.connectionID, process: r.process,
            remote: r.remoteAddress ?? r.host ?? "", port: r.remotePort == 0 ? nil : r.remotePort, host: r.host, outcome: r.outcome.rawValue,
            rule: r.ruleID, direction: (r.direction ?? .outgoing).rawValue, transport: (r.transport ?? .tcp).rawValue,
            bytesSent: r.bytesOut, bytesReceived: r.bytesIn, user: r.userID ?? 0, reportedHost: r.reportedHost, via: r.via)
    }
    /// The connections seen since `since`, asked for in pages: the whole history of a busy Mac is more than one reply can hold.
    static func entries(since: Date, _ filters: Filters, _ service: any ServiceAPI) async throws -> [LogEntry] {
        var entries: [LogEntry] = []
        var pages = Pages()
        while true {
            // Oldest first: what starts while the pages are read comes after them.
            var query = TrafficConnectionsQuery(sort: .firstSeenAscending, limit: 500)
            query.seenSince = Int64(since.timeIntervalSince1970)
            query.ruleID = filters.rule
            query.outcome = filters.outcome.map(TrafficOutcome.init(rawValue:))
            let page = try await pages.next(query, service)
            entries += page.rows.map(entry).filter { matches($0, filters) }
            if page.isLast { return entries }
        }
    }
    /// A connection query read page by page. The store drops its oldest rows while one reads, which moves the others towards the front:
    /// an oldest-first list therefore goes on from the last row it has read, and asks further back when the offset has passed it.
    struct Pages {
        private var offset = 0
        private var last: (firstSeen: Int64, id: String)?
        mutating func next(
            _ query: TrafficConnectionsQuery, _ service: any ServiceAPI
        ) async throws -> (rows: [TrafficConnectionRow], isLast: Bool) {
            var query = query
            query.offset = offset
            if last != nil {
                // One row more, the last one read, shows that nothing lies between the two pages.
                query.offset = max(0, offset - 1)
                query.limit += 1
            }
            func isAfter(_ row: TrafficConnectionRow) -> Bool { last.map { (row.firstSeen, row.connectionID) > ($0.firstSeen, $0.id) } ?? true }
            var page = try await service.trafficConnections(query)
            while last != nil, query.offset > 0, page.first.map(isAfter) ?? true {
                query.offset = max(0, query.offset - query.limit + 1)
                page = try await service.trafficConnections(query)
            }
            offset = query.offset + page.count
            let rows = page.filter(isAfter)
            if query.sort == .firstSeenAscending, let row = rows.last { last = (row.firstSeen, row.connectionID) }
            return (rows, page.count < query.limit)
        }
    }
    /// Whether the program's path holds the `--process` text and the host name or the address holds the `--host` text.
    static func matches(process: String, via: String? = nil, host: String?, address: String?, _ f: Filters) -> Bool {
        if let p = f.process, ![process, via ?? ""].contains(where: { $0.localizedCaseInsensitiveContains(p) }) { return false }
        if let h = f.host, !((host ?? "").localizedCaseInsensitiveContains(h) || (address ?? "").localizedCaseInsensitiveContains(h)) { return false }
        return true
    }
    static func matches(_ e: LogEntry, _ f: Filters) -> Bool {
        if !matches(process: e.process, via: e.via, host: e.reportedHost ?? e.host, address: e.remote, f) { return false }
        if let o = f.outcome, e.outcome != o { return false }
        if let r = f.rule, e.rule != r { return false }
        return true
    }
    private static func program(_ path: String, via: String?) -> String { path + (via.map { " via \($0)" } ?? "") }
    private static func claim(_ name: String?) -> String { name.map { " (the program says \($0), not confirmed)" } ?? "" }
    static func text(_ e: LogEntry, zone: TimeZone) -> String {
        let target = Format.target(e.host ?? e.remote, port: e.port, incoming: e.direction == "incoming")
        return
            "\(Format.timestamp(e.time, zone: zone))  \(e.outcome.padding(toLength: 7, withPad: " ", startingAt: 0))  \(program(e.process, via: e.via))  "
            + "\(e.transport) \(target)"
            + (e.host != nil && e.host != e.remote ? " [\(e.remote)]" : "") + claim(e.reportedHost)
            + "  rule=\(e.rule ?? "-")  sent=\(Format.bytes(e.bytesSent)) recv=\(Format.bytes(e.bytesReceived))" + Format.systemAccount(e.user)
    }

    static func log(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let filters = try Filters(args)
        let window = try Format.parseDuration(args.value("last") ?? "10m")
        let stream = args.flag("stream")
        if !stream { try refuse(args, ["interval", "count"], for: "a listing without --stream") }
        let json = args.flag("json")
        let interval = try number(args.value("interval"), default: 2, name: "--interval")
        let maxPolls = try args.value("count").map { try count($0, "--count") }
        let service = try ctx.service()
        var seen = Set<String>()
        var polls = 0
        // Fixed when the command starts: a cutoff that moved with each poll would skip what lies between two polls further apart than it.
        let cutoff = ctx.env.now().addingTimeInterval(-window)
        var from = cutoff
        repeat {
            let asked = ctx.env.now()
            var entries: [LogEntry] = []
            for e in try await self.entries(since: from, filters, service) where e.time >= cutoff && seen.insert(e.flowID).inserted {
                entries.append(e)
            }
            // The next poll asks only for what was active since a minute before this one; the minute covers late recording.
            from = max(cutoff, asked.addingTimeInterval(-60))
            if json && !stream {
                ctx.raw(try Format.json(entries))
            } else if json {
                for e in entries { ctx.raw(try Format.json(e, pretty: false)) }
            } else {
                for e in entries { ctx.out(text(e, zone: ctx.env.timeZone)) }
            }
            polls += 1
            if !stream || ctx.env.stdout.failure != nil || (maxPolls.map { polls >= $0 } ?? false) { break }
            do { try await ctx.env.sleep(interval) } catch is CancellationError { break }
        } while true
    }

    // MARK: log-traffic

    static let logTrafficSpec = CommandSpec(
        "log-traffic", summary: "Print traffic statistics: connections with bytes in and out, totals, a ranking or a map summary.",
        options: [
            OptionSpec(
                "b", "begin-date", value: "YYYY-MM-DD HH:MM:SS",
                help: "Print connections seen since this local time. Without it only the totals are printed (or the stream, with -s). "
                    + "With --top, --geo or --destinations it sets the window."),
            OptionSpec("e", "end-date", value: "YYYY-MM-DD HH:MM:SS", help: "Stop at connections last seen before this time. Not with --stream."),
            OptionSpec("s", "stream", help: "Poll and print connections whose traffic changed (stop with Ctrl-C)."),
            OptionSpec("j", "json", help: "Output JSON (with --stream one object per line)."),
            OptionSpec(nil, "top", value: "process|host|domain|rule", help: "Print a ranking by total bytes instead of single connections."),
            OptionSpec(nil, "geo", help: "Print connections per place on the map instead of single connections (default: the last hour)."),
            OptionSpec(
                nil, "destinations",
                help: "Print which program talked to which server, kept for good, newest first, instead of single connections. "
                    + "--begin-date limits it to pairs last seen since then."),
            OptionSpec(nil, "group-by", value: "location|country", help: "With --geo: one row per place (default) or per country."),
            OptionSpec(nil, "limit", value: "n", help: "Most rows to print (default 1000, ranking default 10, places default 500)."),
            OptionSpec(nil, "min-bytes", value: "n", help: "Only connections with at least this many bytes in total."),
            OptionSpec(nil, "interval", value: "seconds", help: "Polling interval for --stream. Default 2."),
            OptionSpec(nil, "count", value: "n", help: "With --stream, stop after n polls.")
        ] + filterOptions,
        notes: [
            "Statistics are the calling user's own; for an administrator with those of root and the service accounts, marked user=<id>. "
                + "'allowed' and 'denied' are the decisions recorded with each connection.",
            "Options a mode does not use are refused. --top takes no filter; --geo takes only --process and --outcome, and its --process "
                + "text has to fit one program.",
            "--geo places connections with the host's geolocation database; without one only local-network connections have a place.",
            "--destinations takes --process, --host and --outcome as filters: a pair has an outcome when one of its connections had it, and its "
                + "counters are shown whole. --top, --geo and --destinations reach back as far as the service keeps data, so a window can be years long."
        ])

    static func query(
        _ args: ParsedArguments, filters f: Filters, since: Date?, sort: TrafficConnectionsQuery.Sort, limit: Int, offset: Int
    ) throws -> TrafficConnectionsQuery {
        var q = TrafficConnectionsQuery(sort: sort, limit: limit, offset: offset)
        q.ruleID = f.rule
        q.outcome = f.outcome.map(TrafficOutcome.init(rawValue:))
        q.seenSince = since.map { Int64($0.timeIntervalSince1970) }
        q.minTotalBytes = try args.value("min-bytes").map(byteCount)
        return q
    }
    /// Reads up to `limit` rows in pages of at most 500. `--end-date` is applied here, to the last time seen: the service
    /// bounds the first time seen only (BUG-CLI-06). `--process` and `--host` are applied here too: the service matches a program by
    /// its whole path only, and not the address of a server that has a name.
    static func fetch(
        _ args: ParsedArguments, _ service: any ServiceAPI, filters: Filters, since: Date?, sort: TrafficConnectionsQuery.Sort, end: Date?, limit: Int
    ) async throws -> [TrafficConnectionRow] {
        let last = end.map { Int64($0.timeIntervalSince1970) } ?? Int64.max
        var rows: [TrafficConnectionRow] = []
        var pages = Pages()
        let sifting = filters.process != nil || filters.host != nil
        while rows.count < limit {
            let wanted = sifting ? 500 : min(500, limit - rows.count)
            let page = try await pages.next(query(args, filters: filters, since: since, sort: sort, limit: wanted, offset: 0), service)
            rows += page.rows.filter {
                $0.lastSeen <= last && matches(process: $0.process, via: $0.via, host: $0.reportedHost ?? $0.host, address: $0.remoteAddress, filters)
            }
            if page.isLast { break }
        }
        return Array(rows.prefix(limit))
    }
    /// Options that a mode does not use are refused rather than ignored (BUG-CLI-04).
    static func refuse(_ args: ParsedArguments, _ names: [String], for mode: String) throws {
        for name in names where args.flag(name) || args.value(name) != nil {
            throw CLIError.usage("--\(name) does not apply to \(mode)")
        }
    }
    static func row(_ r: TrafficConnectionRow, zone: TimeZone) -> String {
        let target = Format.target(r.host ?? r.remoteAddress ?? "?", port: r.remotePort, incoming: r.direction == .incoming)
        return
            "\(Format.timestamp(unix: r.firstSeen, zone: zone))  \(r.outcome.rawValue.padding(toLength: 7, withPad: " ", startingAt: 0))  \(program(r.process, via: r.via))  "
            + "\(target)\(claim(r.reportedHost))  in=\(Format.bytes(r.bytesIn)) out=\(Format.bytes(r.bytesOut))  "
            + "rule=\(r.ruleID ?? "-")\(r.closedAt == nil ? "  (open)" : "")" + Format.systemAccount(r.userID)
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
        if args.value("group-by") != nil && !args.flag("geo") { throw CLIError.usage("--group-by needs --geo") }
        if [args.flag("geo"), args.value("top") != nil, args.flag("destinations")].filter({ $0 }).count > 1 {
            throw CLIError.usage("--geo, --top and --destinations exclude each other")
        }
        let service = try ctx.service()
        if args.flag("destinations") {
            try await destinations(args, ctx, service: service, filters: filters, since: begin, json: json)
            return
        }
        if args.flag("geo") {
            try await geoSummary(args, ctx, service: service, filters: filters, since: begin, json: json)
            return
        }
        if let dimension = args.value("top") {
            guard let dim = TrafficDimension(rawValue: dimension), [.process, .host, .domain, .rule].contains(dim) else {
                throw CLIError.usage("--top must be process, host, domain or rule")
            }
            try refuse(args, ["process", "host", "outcome", "rule", "min-bytes", "end-date", "stream", "interval", "count"], for: "--top")
            let limit = try args.value("limit").map { try count($0, "--limit") } ?? 10
            guard limit <= 1000 else { throw CLIError.usage("--limit for --top is at most 1000") }
            let window = begin.map { Int64(ctx.env.now().timeIntervalSince($0)) }
            guard window == nil || window! > 0 else { throw CLIError.usage("--begin-date is in the future") }
            let ranks = try await ranking(dim, window: window, limit: limit, service)
            if json {
                ctx.raw(try Format.json(ranks))
            } else if ranks.isEmpty {
                ctx.out("No traffic recorded.")
            } else {
                ctx.raw(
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
            try refuse(args, ["process", "host", "outcome", "rule", "min-bytes", "end-date", "limit", "interval", "count"], for: "the totals")
            let o = try await service.trafficOverview()
            if json {
                ctx.raw(try Format.json(o))
                return
            }
            ctx.out(
                "Totals: in \(Format.bytes(o.all.bytesIn)), out \(Format.bytes(o.all.bytesOut)), \(Format.count(o.all.connections, "connection")) "
                    + "(\(o.all.allowed) allowed, \(o.all.denied) denied), \(o.activeConnections) active"
            )
            ctx.out("Hidden: in \(Format.bytes(o.hidden.bytesIn)), out \(Format.bytes(o.hidden.bytesOut))")
            ctx.err("Use --begin-date to list connections, --top for a ranking, or --stream to follow.")
            return
        }
        let limit = try args.value("limit").map { try count($0, "--limit") } ?? 1000
        if !stream {
            try refuse(args, ["interval", "count"], for: "a listing without --stream")
            let rows = try await fetch(args, service, filters: filters, since: begin, sort: .firstSeenAscending, end: end, limit: limit)
            if json { ctx.raw(try Format.json(rows)) } else { rows.forEach { ctx.out(row($0, zone: zone)) } }
            noteDefaultLimit(args, ctx, reached: rows.count >= limit, Format.count(limit, "connection"), missing: "newer")
            return
        }
        let interval = try number(args.value("interval"), default: 2, name: "--interval")
        let maxPolls = try args.value("count").map { try count($0, "--count") }
        var known: [String: UInt64] = [:]
        var polls = 0
        // Each poll looks back to a minute before the one before it, however long ago that was; the minute covers late recording.
        var from = ctx.env.now().addingTimeInterval(-60)
        repeat {
            let asked = ctx.env.now()
            // Newest activity first: a connection that starts now is on the first page however many older ones match (BUG-CLI-03).
            // Only the first poll reaches back to --begin-date: what an earlier one has seen and has not changed since is not asked for again, so
            // one row over the limit means that rows are lost.
            let since = polls == 0 ? begin ?? from : max(begin ?? from, from)
            let page = try await fetch(args, service, filters: filters, since: since, sort: .lastSeenDescending, end: nil, limit: limit + 1)
            from = asked.addingTimeInterval(-60)
            if page.count > limit {
                ctx.err("note: more than \(Format.count(limit, "connection")) to print, so the older ones are left out (raise --limit or shorten --interval)")
            }
            for r in page.prefix(limit) {
                let total = r.bytesIn &+ r.bytesOut &+ (r.closedAt == nil ? 0 : 1)
                if known[r.connectionID] == total { continue }
                known[r.connectionID] = total
                if json { ctx.raw(try Format.json(r, pretty: false)) } else { ctx.out(row(r, zone: zone)) }
            }
            polls += 1
            if ctx.env.stdout.failure != nil || (maxPolls.map { polls >= $0 } ?? false) { break }
            do { try await ctx.env.sleep(interval) } catch is CancellationError { break }
        } while true
    }

    /// The biggest by bytes, then by connections those that moved none: a blocking rule or a program that was only refused has no bytes.
    static func ranking(_ dimension: TrafficDimension, window: Int64?, limit: Int, _ service: any ServiceAPI) async throws -> [TrafficRank] {
        // Asked for first, and twice as many: enough to fill the list however many of them also have bytes.
        let counted = try await service.trafficTop(
            TrafficTopQuery(dimension: dimension, windowSeconds: window, metric: .connections, limit: min(limit, 500) * 2))
        var ranks = try await service.trafficTop(TrafficTopQuery(dimension: dimension, windowSeconds: window, metric: .totalBytes, limit: limit))
        guard ranks.count < limit else { return ranks }
        // The ranking by bytes holds everything that has any, so what this adds has none.
        let named = Set(ranks.map(\.name))
        ranks += counted.filter { !named.contains($0.name) }.prefix(limit - ranks.count)
        return ranks
    }

    /// A list that ends at the default limit looks complete. Someone who gave a limit knows of it.
    static func noteDefaultLimit(_ args: ParsedArguments, _ ctx: CommandContext, reached: Bool, _ printed: String, missing: String) {
        guard reached, args.value("limit") == nil else { return }
        ctx.err("note: stopped after \(printed); there may be \(missing) ones (raise --limit)")
    }

    /// `log-traffic --geo`: the service's map summary, one row per place or country. The window is `--begin-date` to now, or the
    /// last hour; the service accepts up to 1,000 years.
    static func geoSummary(
        _ args: ParsedArguments, _ ctx: CommandContext, service: any ServiceAPI, filters: Filters, since begin: Date?, json: Bool
    ) async throws {
        try refuse(args, ["host", "rule", "min-bytes", "end-date", "stream", "interval", "count"], for: "--geo")
        let groupBy: TrafficGeoSummaryQuery.GroupBy
        switch args.value("group-by") ?? "location" {
        case "location": groupBy = .location
        case "country": groupBy = .country
        default: throw CLIError.usage("--group-by must be location or country")
        }
        let window = begin.map { Int64(ctx.env.now().timeIntervalSince($0)) } ?? 3600
        guard window > 0 else { throw CLIError.usage("--begin-date is in the future") }
        guard window <= TrafficWindow.maximumSeconds else { throw CLIError.usage("--begin-date is more than 1,000 years back") }
        let limit = try args.value("limit").map { try count($0, "--limit") } ?? 500
        guard limit <= 2000 else { throw CLIError.usage("--limit for --geo is at most 2000") }
        var geoQuery = TrafficGeoSummaryQuery(windowSeconds: window, groupBy: groupBy, limit: limit)
        geoQuery.outcome = filters.outcome.map(TrafficOutcome.init(rawValue:))
        if let text = filters.process { geoQuery.process = try await wholePath(text, window: window, service) }
        let summary = try await service.trafficGeoSummary(geoQuery)
        if json {
            ctx.raw(try Format.json(summary))
            return
        }
        if summary.groups.isEmpty {
            ctx.out("No connections in this window.")
        } else {
            let rows: [[String]] = summary.groups.map { g in
                [
                    placeName(g.location), String(g.connections), String(g.activeConnections), String(g.allowed), String(g.denied),
                    Format.bytes(g.bytesIn), Format.bytes(g.bytesOut), Format.timestamp(unix: g.lastSeen, zone: ctx.env.timeZone)
                ]
            }
            let header = groupBy == .country ? "COUNTRY" : "PLACE"
            ctx.raw(Format.table([header, "CONNECTIONS", "ACTIVE", "ALLOWED", "DENIED", "IN", "OUT", "LAST SEEN"], rows))
        }
        ctx.out("\(Format.count(summary.totalConnections, "connection")) in the last \(Format.count(summary.windowSeconds, "second")).")
        tellGaps(of: summary, ctx)
        if let attribution = summary.attribution { ctx.out(attribution) }
    }
    /// What the places listed do not cover.
    private static func tellGaps(of summary: TrafficGeoSummary, _ ctx: CommandContext) {
        if !summary.databaseAvailable { ctx.err("This host has no geolocation database: only local-network connections have a place.") }
        let placed = summary.groups.reduce(0) { $0 + $1.connections }
        if placed < summary.totalConnections {
            ctx.err("note: \(Format.count(summary.totalConnections - placed, "connection")) to more places than are listed (raise --limit)")
        }
        if summary.truncated { ctx.err("More connections matched than the service examines (20,000); the places cover the most recent ones.") }
    }
    /// The service counts the map summary itself and knows a program by its whole path only: the recorded program that holds `text`.
    static func wholePath(_ text: String, window: Int64, _ service: any ServiceAPI) async throws -> String {
        // A ranking leaves out what counts nothing in its measure: by connections a program whose connections were all refused is listed, by
        // bytes one whose connection was opened before the window.
        var names = Set<String>()
        for metric in [TrafficMetric.connections, .totalBytes] {
            let ranks = try await service.trafficTop(TrafficTopQuery(dimension: .process, windowSeconds: window, metric: metric, limit: 1000))
            names.formUnion(ranks.map(\.name))
        }
        if names.contains(text) { return text }
        let found = names.filter { $0.localizedCaseInsensitiveContains(text) }.sorted()
        if found.count > 1 {
            throw CLIError.usage("--process fits several programs, give one path whole: \(found.joined(separator: ", "))")
        }
        return found.first ?? text
    }
    static func placeName(_ location: TrafficLocation) -> String {
        switch location.kind {
        case .localNetwork: return "Local network"
        case .unknown: return "Unknown location"
        case .located:
            let parts = [location.city, location.region, location.countryCode].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? "Unknown location" : parts.joined(separator: ", ")
        }
    }

    static func number(_ text: String?, default value: Double, name: String) throws -> Double {
        guard let text else { return value }
        guard let n = Double(text), n.isFinite, n >= 0.1, n <= 3600 else { throw CLIError.usage("\(name) needs seconds between 0.1 and 3600") }
        return n
    }
    static func byteCount(_ text: String) throws -> UInt64 {
        guard let n = UInt64(text) else { throw CLIError.usage("--min-bytes needs a whole number of bytes") }
        return n
    }
    static func count(_ text: String, _ name: String) throws -> Int {
        guard let n = Int(text), n >= 1, n <= 1_000_000 else { throw CLIError.usage("\(name) needs a whole number from 1 to 1000000") }
        return n
    }
}
