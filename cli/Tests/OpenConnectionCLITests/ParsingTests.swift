import XCTest
@testable import OpenConnectionCLI

final class ParsingTests: XCTestCase {
    let spec = CommandSpec(
        "demo", summary: "Demo.",
        options: [
            OptionSpec("a", "all", help: "all"), OptionSpec("b", "bee", help: "bee"),
            OptionSpec("l", "last", value: "time", help: "last"), OptionSpec("e", "enable", value: "name", repeatable: true, help: "enable")
        ],
        positionals: [PositionalSpec("file", required: true), PositionalSpec("more", variadic: true)])

    func testLongShortAndClusteredOptions() throws {
        let p = try ArgumentParser.parse(["-ab", "--last=30m", "-e", "x", "-ey", "file", "rest1", "rest2"], spec: spec)
        XCTAssertTrue(p.flag("all") && p.flag("bee"))
        XCTAssertEqual(p.value("last"), "30m")
        XCTAssertEqual(p.all("enable"), ["x", "y"])
        XCTAssertEqual(p.positionals, ["file", "rest1", "rest2"])
    }
    func testAttachedShortValueAndSeparatedLongValue() throws {
        let p = try ArgumentParser.parse(["-l10m", "f"], spec: spec)
        XCTAssertEqual(p.value("last"), "10m")
        XCTAssertEqual(try ArgumentParser.parse(["--last", "2h", "f"], spec: spec).value("last"), "2h")
    }
    func testClusterEndingWithValueOption() throws {
        let p = try ArgumentParser.parse(["-al", "5", "f"], spec: spec)
        XCTAssertTrue(p.flag("all"))
        XCTAssertEqual(p.value("last"), "5")
    }
    func testErrors() {
        XCTAssertThrowsError(try ArgumentParser.parse(["--nope", "f"], spec: spec)) { XCTAssertEqual($0 as? ParseError, .unknownOption("--nope")) }
        XCTAssertThrowsError(try ArgumentParser.parse(["-x", "f"], spec: spec)) { XCTAssertEqual($0 as? ParseError, .unknownOption("-x")) }
        XCTAssertThrowsError(try ArgumentParser.parse(["f", "-l"], spec: spec)) { XCTAssertEqual($0 as? ParseError, .missingValue("-l")) }
        XCTAssertThrowsError(try ArgumentParser.parse(["--all=1", "f"], spec: spec)) { XCTAssertEqual($0 as? ParseError, .unexpectedValue("--all")) }
        XCTAssertThrowsError(try ArgumentParser.parse([], spec: spec)) { XCTAssertEqual($0 as? ParseError, .missingArgument("file")) }
        XCTAssertThrowsError(try ArgumentParser.parse(["-l1", "-l2", "f"], spec: spec))
        let single = CommandSpec("one", summary: "", positionals: [PositionalSpec("a")])
        XCTAssertThrowsError(try ArgumentParser.parse(["x", "y"], spec: single)) { XCTAssertEqual($0 as? ParseError, .tooManyArguments("y")) }
    }
    func testDoubleDashEndsOptions() throws {
        let p = try ArgumentParser.parse(
            ["--", "-a"], spec: CommandSpec("x", summary: "", options: [OptionSpec("a", "all", help: "")], positionals: [PositionalSpec("f", variadic: true)]))
        XCTAssertEqual(p.positionals, ["-a"])
        XCTAssertFalse(p.flag("all"))
    }
    func testHelpStopsParsing() throws {
        XCTAssertTrue(try ArgumentParser.parse(["--help"], spec: spec).helpRequested)
        XCTAssertTrue(try ArgumentParser.parse(["-h"], spec: spec).helpRequested)
    }
    func testHelpTextListsOptionsAndUsage() {
        let help = spec.help
        XCTAssertTrue(help.hasPrefix("usage: openconnection demo [options] <file> [<more>...]"), help)
        XCTAssertTrue(help.contains("-l, --last <time>"))
        XCTAssertTrue(help.contains("-h, --help"))
    }
    func testEveryVendorCommandExistsWithVendorOptionNames() {
        let vendor: [String: [String]] = [
            "capture-traffic": ["via", "pcap"], "debug-categories": ["add", "delete", "set", "factory-reset"], "export-model": [],
            "list-preferences": ["global-only", "user-only"], "log": ["last", "stream", "json"], "log-traffic": ["begin-date", "end-date", "stream"],
            "profile": ["activate", "deactivate-all"], "read-preference": [], "recrypt-config": ["current-password", "password"],
            "restore-model": ["list-users", "map-users", "password", "preserve-terminal-access"], "restrictions": [],
            "rulegroup": ["enable", "disable"], "update-rule-groups": ["apple-apps", "third-party-apps"], "write-preference": ["remove"]
        ]
        for (name, options) in vendor {
            guard let c = CLI.commands.first(where: { $0.spec.name == name }) else {
                XCTFail("missing \(name)")
                continue
            }
            for o in options { XCTAssertTrue(c.spec.options.contains { $0.long == o }, "\(name) lacks --\(o)") }
        }
        XCTAssertEqual(CLI.commands.count, vendor.count + 2, "the vendor commands plus dns-log and erase-history")
        XCTAssertTrue(CLI.commands.contains { $0.spec.name == "dns-log" })
        XCTAssertTrue(CLI.commands.contains { $0.spec.name == "erase-history" })
    }
    func testDurationAndDateParsing() throws {
        XCTAssertEqual(try Format.parseDuration("10"), 600)
        XCTAssertEqual(try Format.parseDuration("2h"), 7200)
        XCTAssertEqual(try Format.parseDuration("1d"), 86400)
        XCTAssertEqual(try Format.parseDuration("30s"), 30)
        for bad in ["", "0m", "-5m", "abc", "1x", "1e99d"] { XCTAssertThrowsError(try Format.parseDuration(bad), bad) }
        let utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(try Format.parseDate("2026-10-27 14:03:11", zone: utc).timeIntervalSince1970, 1_793_109_791)
        XCTAssertEqual(try Format.parseDate("2026-10-27", zone: utc).timeIntervalSince1970, 1_793_059_200)
        XCTAssertThrowsError(try Format.parseDate("27.10.2026", zone: utc))
        XCTAssertThrowsError(try Format.parseDate("2026-13-40 00:00:00", zone: utc))
    }
    func testJSONValuePathsAndFlattening() {
        var v = JSONValue.object([:])
        v.set("settings.security.allowTerminalAccess", to: .bool(true))
        v.set("flat.key", to: .string("x"))
        v.set("n", to: .number(3))
        XCTAssertEqual(v.lookup("settings.security.allowTerminalAccess"), .bool(true))
        XCTAssertEqual(v.flattened().map(\.0), ["flat.key", "n", "settings.security.allowTerminalAccess"])
        v.set("settings.security.allowTerminalAccess", to: nil)
        XCTAssertNil(v.lookup("settings.security.allowTerminalAccess"))
        XCTAssertEqual(JSONValue.fromCommandLine("true", forceString: false), .bool(true))
        XCTAssertEqual(JSONValue.fromCommandLine("true", forceString: true), .string("true"))
        XCTAssertEqual(JSONValue.fromCommandLine("hello world", forceString: false), .string("hello world"))
        XCTAssertEqual(JSONValue.fromCommandLine("[1,2]", forceString: false), .array([.number(1), .number(2)]))
        XCTAssertEqual(JSONValue.string("a").compact, "a")
        XCTAssertEqual(JSONValue.bool(false).compact, "false")
    }
    func testFormatting() {
        XCTAssertEqual(Format.bytes(0), "0 B")
        XCTAssertEqual(Format.bytes(1536), "1.5 KiB")
        XCTAssertEqual(Format.bytes(5 * 1024 * 1024), "5.0 MiB")
        XCTAssertEqual(Format.table(["A", "BB"], [["xxx", "1"], ["y", "22"]]), "A    BB\nxxx  1\ny    22")
    }
}
