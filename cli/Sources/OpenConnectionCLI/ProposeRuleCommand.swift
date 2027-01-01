import Foundation
import PolicyCore
import PolicyWire

/// `propose-rule`: suggests a rule that decides nothing until the owner allows it in the app.
enum ProposeRuleCommand {
    static let spec = CommandSpec(
        "propose-rule", summary: "Suggest a rule. It does nothing until you allow it in the app.",
        options: [
            OptionSpec(
                "a", "app", value: "path",
                help: "The program the rule is about: an app or an executable. Without it, every program of yours. "
                    + "A tool started inside an app counts as that app, and the rule does not apply to it there."),
            OptionSpec("s", "subdomains", help: "Include the names below the host name."),
            OptionSpec("p", "port", value: "port", help: "Only this port."), OptionSpec("t", "tcp", help: "Only TCP."),
            OptionSpec("u", "udp", help: "Only UDP."), OptionSpec("j", "json", help: "Print the answer as JSON.")
        ], positionals: [PositionalSpec("allow|deny", required: true), PositionalSpec("host-or-address", required: true)],
        notes: [
            "This needs no permission: the service stores the rule switched off, and only the app can allow it. The app's Security settings list "
                + "the call.",
            "Example: 'propose-rule allow api.example.com --app /Applications/Example.app --port 443 --tcp'."
        ])

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        guard args.positionals.count == 2, let action = Action(rawValue: args.positionals[0]), action != .ask else {
            throw CLIError.usage("give 'allow' or 'deny' and a host name or an IP address")
        }
        var proposal = RuleProposal(action: action)
        let target = args.positionals[1]
        if PolicyValidator.isValid(Destination(.ip, target)) {
            guard !args.flag("subdomains") else { throw CLIError.usage("--subdomains goes with a host name") }
            proposal.address = target
        } else {
            guard let name = HostArgument.name(target) else { throw CLIError.usage(HostArgument.refusal(of: target, or: "a host name", subdomains: true)) }
            proposal.host = name
            if args.flag("subdomains") { proposal.includeSubdomains = true }
        }
        if let text = args.value("port") {
            guard let port = UInt16(text), port > 0 else { throw CLIError.usage("'\(text)' is not a port") }
            proposal.port = port
        }
        switch (args.flag("tcp"), args.flag("udp")) {
        case (true, true): throw CLIError.usage("--tcp and --udp exclude each other; without either the rule covers both")
        case (true, false): proposal.transport = .tcp
        case (false, true): proposal.transport = .udp
        case (false, false): break
        }
        proposal.process = try args.value("app").map(ctx.env.programIdentity)
        let result = try await ctx.service().proposeRule(proposal)
        if args.flag("json") { return ctx.raw(try Format.json(result)) }
        let program = proposal.process.map { " for \($0.path)" } ?? ""
        ctx.out("Suggested: \(action.rawValue) \(target)\(program) (rule \(result.ruleID)). It does nothing until you allow it in the app.")
        if let note = proposal.process.flatMap({ RuleCommand.insideAnotherApp($0.path) }) { ctx.out(note) }
    }
}
