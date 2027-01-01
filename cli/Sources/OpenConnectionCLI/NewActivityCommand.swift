import Foundation
import PolicyCore
import PolicyWire

/// `new-activity`: what programs did for the first time, the unusual first and the usual as numbers only.
enum NewActivityCommand {
    static let spec = CommandSpec(
        "new-activity", summary: "List programs that talked to servers they had not talked to before.",
        options: [
            OptionSpec("l", "last", value: "time", help: "How far back to look: 30m, 24h or 7d (default 24h, at most 90d)."),
            OptionSpec("a", "app", value: "path", help: "Only this program: an app or an executable."),
            OptionSpec("u", "since-update", help: "With --app: everything since the program's latest update."),
            OptionSpec("v", "verbose", help: "List the servers of every program, also where new ones are usual."),
            OptionSpec("j", "json", help: "Print the result as JSON.")
        ],
        notes: [
            "It reads the recorded connection history and compares each program with its own past. It blocks nothing and changes nothing.",
            "A server counts as its site: another host of a known site is not new. The local network is left out, and a helper counts as the app "
                + "that started it.",
            "A new server alone does not show that a program does anything wrong."
        ])

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        var query = TrafficNewActivityQuery()
        if args.flag("since-update") {
            guard args.value("app") != nil, args.value("last") == nil else { throw CLIError.usage("--since-update needs --app and goes without --last") }
            query.sinceUpdate = true
        }
        if let text = args.value("last") { query.windowSeconds = try seconds(text) }
        query.process = try args.value("app").map { try ctx.env.programIdentity($0).path }
        let reply = try await ctx.service().trafficNewActivity(query)
        if args.flag("json") { ctx.raw(try Format.json(reply)) } else { report(reply, args, ctx) }
    }

    private static func seconds(_ text: String) throws -> Int64 {
        let units: [Character: Int64] = ["m": 60, "h": 3_600, "d": 86_400]
        guard let unit = text.last.flatMap({ units[$0] }), let count = Int64(text.dropLast()), count > 0,
            count <= TrafficNewActivityQuery.maximumWindowSeconds / unit
        else { throw CLIError.usage("'\(text)' is not a time like 30m, 24h or 7d (at most 90d)") }
        return count * unit
    }

    private static func report(_ reply: TrafficNewActivity, _ args: ParsedArguments, _ ctx: CommandContext) {
        func time(_ seconds: Int64) -> String { Format.timestamp(unix: seconds, zone: ctx.env.timeZone) }
        if !reply.recording { ctx.out("The connection history is switched off, so nothing new is noticed now.") }
        ctx.out("From \(time(reply.since)) to \(time(reply.until)):")
        if let start = reply.historyStart, reply.since < start + 3 * 86_400 {
            ctx.out("The history begins at \(time(start)), so what was usual before is not known yet.")
        }
        let everything = args.flag("verbose") || args.value("app") != nil
        section(.notable, "Seldom talk to new servers, but did", reply, servers: true, ctx)
        section(.newProgram, "Connected for the first time", reply, servers: true, ctx)
        section(.updated, "Updated, and nothing else new", reply, servers: true, ctx)
        section(.learning, "Known for less than three days", reply, servers: everything, ctx)
        section(.routine, "New servers are usual for them", reply, servers: everything, ctx)
        if reply.programs.isEmpty { ctx.out("Nothing new.") }
        if reply.programCount > reply.programs.count {
            let more = reply.programCount - reply.programs.count
            ctx.out("\(Format.count(more, "more program is", "more programs are")) not listed.")
        }
    }

    private static func section(
        _ kind: ProgramActivityRow.Kind, _ title: String, _ reply: TrafficNewActivity, servers: Bool, _ ctx: CommandContext
    ) {
        let programs = reply.programs.filter { $0.kind == kind }
        guard !programs.isEmpty else { return }
        ctx.out("\(title):")
        func time(_ seconds: Int64) -> String { Format.timestamp(unix: seconds, zone: ctx.env.timeZone) }
        for program in programs {
            var facts: [String] = []
            if program.newServerCount > 0 { facts.append("\(program.newServerCount) new \(program.newServerCount == 1 ? "server" : "servers")") }
            if kind == .notable || kind == .routine { facts.append("usually " + String(format: "%.1f", program.usualPerDay) + " a day") }
            facts += program.updates.map { "updated \(time($0))" }
            ctx.out("  \(program.process): " + facts.joined(separator: ", "))
            guard servers else { continue }
            for server in program.newServers {
                ctx.out(
                    "    \(server.name)  since \(time(server.firstSeen))"
                        + "  connections=\(server.connections) (\(server.allowed) allowed, \(server.denied) denied)"
                        + "  in=\(Format.bytes(server.bytesIn)) out=\(Format.bytes(server.bytesOut))" + (server.newToUser ? "  new to every program" : ""))
            }
            if program.newServerCount > program.newServers.count { ctx.out("    and \(program.newServerCount - program.newServers.count) more") }
        }
    }
}
