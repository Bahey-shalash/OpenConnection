import Foundation
import PolicyCore

/// One option of a command. `value` names the argument in help text; nil means a flag.
public struct OptionSpec: Sendable {
    public let short: Character?
    public let long: String
    public let value: String?
    public let help: String
    public let repeatable: Bool
    public init(_ short: Character?, _ long: String, value: String? = nil, repeatable: Bool = false, help: String) {
        self.short = short
        self.long = long
        self.value = value
        self.repeatable = repeatable
        self.help = help
    }
}
public struct PositionalSpec: Sendable {
    public let name: String
    public let required: Bool
    public let variadic: Bool
    public init(_ name: String, required: Bool = false, variadic: Bool = false) {
        self.name = name
        self.required = required
        self.variadic = variadic
    }
}
public struct CommandSpec: Sendable {
    public let name: String
    public let summary: String
    public let options: [OptionSpec]
    public let positionals: [PositionalSpec]
    public let notes: [String]
    public init(_ name: String, summary: String, options: [OptionSpec] = [], positionals: [PositionalSpec] = [], notes: [String] = []) {
        self.name = name
        self.summary = summary
        self.options = options
        self.positionals = positionals
        self.notes = notes
    }

    public var usageLine: String {
        var parts = ["openconnection", name]
        if !options.isEmpty { parts.append("[options]") }
        for p in positionals {
            let core = "<\(p.name)>" + (p.variadic ? "..." : "")
            parts.append(p.required ? core : "[\(core)]")
        }
        return "usage: " + parts.joined(separator: " ")
    }
    public var help: String {
        var lines = [usageLine, "", summary]
        lines.append("")
        lines.append("Options:")
        let all = [OptionSpec("h", "help", help: "Print this help and exit.")] + options
        lines.append(contentsOf: Self.optionLines(all))
        for note in notes {
            lines.append("")
            lines.append(note)
        }
        return lines.joined(separator: "\n") + "\n"
    }
    static func optionLines(_ options: [OptionSpec]) -> [String] {
        options.flatMap { o -> [String] in
            var head = "  "
            head += o.short.map { "-\($0), " } ?? "    "
            head += "--\(o.long)"
            if let v = o.value { head += " <\(v)>" }
            return [head, "        " + o.help]
        }
    }
}

public enum ParseError: Error, Equatable, CustomStringConvertible {
    case unknownOption(String), missingValue(String), unexpectedValue(String), missingArgument(String), tooManyArguments(String), invalid(String)
    public var description: String {
        switch self {
        case .unknownOption(let o): "unknown option \(o)"
        case .missingValue(let o): "option \(o) needs a value"
        case .unexpectedValue(let o): "option \(o) does not take a value"
        case .missingArgument(let n): "missing argument <\(n)>"
        case .tooManyArguments(let a): "unexpected argument \(a)"
        case .invalid(let m): m
        }
    }
}

public struct ParsedArguments: Equatable, Sendable {
    public var flags: Set<String> = []
    public var values: [String: [String]] = [:]
    public var positionals: [String] = []
    public var helpRequested = false
    public func flag(_ long: String) -> Bool { flags.contains(long) }
    public func value(_ long: String) -> String? { values[long]?.last }
    public func all(_ long: String) -> [String] { values[long] ?? [] }
}

public enum ArgumentParser {
    /// Parses `arguments` (without the command name) against `spec`. Supports `--long value`, `--long=value`,
    /// `-x value`, `-xVALUE`, clustered flags (`-ab`), negative numbers as arguments, and `--` to end options. `-h/--help` stops parsing.
    public static func parse(_ arguments: [String], spec: CommandSpec) throws -> ParsedArguments {
        try parse(arguments, options: spec.options, positionals: spec.positionals)
    }
    public static func parse(_ arguments: [String], options: [OptionSpec], positionals: [PositionalSpec]) throws -> ParsedArguments {
        var result = ParsedArguments()
        var index = 0
        var optionsEnded = false
        func record(_ option: OptionSpec, _ value: String?) throws {
            if let _ = option.value {
                guard let value else { throw ParseError.missingValue("--" + option.long) }
                if !option.repeatable, result.values[option.long] != nil { throw ParseError.invalid("option --\(option.long) given more than once") }
                result.values[option.long, default: []].append(value)
            } else {
                guard value == nil else { throw ParseError.unexpectedValue("--" + option.long) }
                result.flags.insert(option.long)
            }
        }
        while index < arguments.count {
            let arg = arguments[index]
            index += 1
            // A number below zero is a value: no option is a digit.
            if optionsEnded || arg == "-" || !arg.hasPrefix("-") || arg.dropFirst().first?.isNumber == true && Double(arg) != nil {
                result.positionals.append(arg)
                continue
            }
            if arg == "--" {
                optionsEnded = true
                continue
            }
            if arg.hasPrefix("--") {
                let body = String(arg.dropFirst(2))
                let name: String
                let inline: String?
                if let eq = body.firstIndex(of: "=") {
                    name = String(body[..<eq])
                    inline = String(body[body.index(after: eq)...])
                } else {
                    name = body
                    inline = nil
                }
                if name == "help" {
                    result.helpRequested = true
                    return result
                }
                guard let option = options.first(where: { $0.long == name }) else { throw ParseError.unknownOption("--" + name) }
                if option.value != nil, inline == nil {
                    guard index < arguments.count else { throw ParseError.missingValue("--" + name) }
                    try record(option, arguments[index])
                    index += 1
                } else {
                    try record(option, inline)
                }
                continue
            }
            // Short cluster.
            let chars = Array(arg.dropFirst())
            var position = 0
            while position < chars.count {
                let c = chars[position]
                position += 1
                if c == "h" {
                    result.helpRequested = true
                    return result
                }
                guard let option = options.first(where: { $0.short == c }) else { throw ParseError.unknownOption("-\(c)") }
                if option.value != nil {
                    if position < chars.count {
                        try record(option, String(chars[position...]))
                        position = chars.count
                    } else {
                        guard index < arguments.count else { throw ParseError.missingValue("-\(c)") }
                        try record(option, arguments[index])
                        index += 1
                    }
                } else {
                    try record(option, nil)
                }
            }
        }
        // Positionals.
        var remaining = result.positionals[...]
        for spec in positionals {
            if spec.variadic {
                if spec.required, remaining.isEmpty { throw ParseError.missingArgument(spec.name) }
                remaining = []
                continue
            }
            if remaining.isEmpty { if spec.required { throw ParseError.missingArgument(spec.name) } else { continue } }
            remaining = remaining.dropFirst()
        }
        if let extra = remaining.first { throw ParseError.tooManyArguments(extra) }
        return result
    }
}

enum HostArgument {
    /// The name as rules hold it, or nil. No name ends in a number, so `999.1.1.1` or `010.0.0.1` is a mistyped address: taken as a name, a
    /// rule for it would match nothing.
    static func name(_ text: String) -> String? {
        guard let name = HostnameNormalizer.aceName(text, trailingDot: .stripOne), let last = name.split(separator: ".").last else { return nil }
        let isNumber = last.allSatisfy(\.isNumber) || last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)
        return isNumber ? nil : name
    }

    /// Why `text` is no name, with what to write instead for the two things people paste: a web address and `*.example.com`.
    static func refusal(of text: String, or kinds: String, subdomains: Bool) -> String {
        let plain = "'\(text)' is not \(kinds)"
        if text.hasPrefix("*."), let site = name(String(text.dropFirst(2))) {
            return plain + "; write \(site)" + (subdomains ? " --subdomains for the names below it" : "")
        }
        if text.contains("://"), let host = URL(string: text)?.host, let site = name(host) { return plain + "; write the name alone: \(site)" }
        return plain
    }
}
