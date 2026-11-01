import Foundation
import Testing

@testable import OpenConnectionCLI

/// The command line parser and the help it prints.
struct ArgumentParserTests {
    let spec = CommandSpec(
        "demo", summary: "Demo.",
        options: [
            OptionSpec("a", "all", help: "all"), OptionSpec("b", "bee", help: "bee"),
            OptionSpec("l", "last", value: "time", help: "last"), OptionSpec("e", "enable", value: "name", repeatable: true, help: "enable")
        ],
        positionals: [PositionalSpec("file", required: true), PositionalSpec("more", variadic: true)])

    @Test("long short and clustered options")
    func longShortAndClusteredOptions() throws {
        let p = try ArgumentParser.parse(["-ab", "--last=30m", "-e", "x", "-ey", "file", "rest1", "rest2"], spec: spec)
        #expect(p.flag("all") && p.flag("bee"))
        #expect(p.value("last") == "30m")
        #expect(p.all("enable") == ["x", "y"])
        #expect(p.positionals == ["file", "rest1", "rest2"])
    }

    @Test("attached short value and separated long value")
    func attachedShortValueAndSeparatedLongValue() throws {
        let p = try ArgumentParser.parse(["-l10m", "f"], spec: spec)
        #expect(p.value("last") == "10m")
        #expect(try ArgumentParser.parse(["--last", "2h", "f"], spec: spec).value("last") == "2h")
    }

    @Test("cluster ending with value option")
    func clusterEndingWithValueOption() throws {
        let p = try ArgumentParser.parse(["-al", "5", "f"], spec: spec)
        #expect(p.flag("all"))
        #expect(p.value("last") == "5")
    }

    @Test("errors")
    func errors() {
        #expect(throws: ParseError.unknownOption("--nope")) { try ArgumentParser.parse(["--nope", "f"], spec: spec) }
        #expect(throws: ParseError.unknownOption("-x")) { try ArgumentParser.parse(["-x", "f"], spec: spec) }
        #expect(throws: ParseError.missingValue("-l")) { try ArgumentParser.parse(["f", "-l"], spec: spec) }
        #expect(throws: ParseError.unexpectedValue("--all")) { try ArgumentParser.parse(["--all=1", "f"], spec: spec) }
        #expect(throws: ParseError.missingArgument("file")) { try ArgumentParser.parse([], spec: spec) }
        #expect(throws: (any Error).self) { try ArgumentParser.parse(["-l1", "-l2", "f"], spec: spec) }
        let single = CommandSpec("one", summary: "", positionals: [PositionalSpec("a")])
        #expect(throws: ParseError.tooManyArguments("y")) { try ArgumentParser.parse(["x", "y"], spec: single) }
    }

    @Test("double dash ends options")
    func doubleDashEndsOptions() throws {
        let p = try ArgumentParser.parse(
            ["--", "-a"], spec: CommandSpec("x", summary: "", options: [OptionSpec("a", "all", help: "")], positionals: [PositionalSpec("f", variadic: true)]))
        #expect(p.positionals == ["-a"])
        #expect(!p.flag("all"))
    }

    @Test("help stops parsing")
    func helpStopsParsing() throws {
        #expect(try ArgumentParser.parse(["--help"], spec: spec).helpRequested)
        #expect(try ArgumentParser.parse(["-h"], spec: spec).helpRequested)
    }

    @Test("help text lists options and usage")
    func helpTextListsOptionsAndUsage() {
        let help = spec.help
        #expect(help.hasPrefix("usage: openconnection demo [options] <file> [<more>...]"), "\(help)")
        #expect(help.contains("-l, --last <time>"))
        #expect(help.contains("-h, --help"))
    }
}
