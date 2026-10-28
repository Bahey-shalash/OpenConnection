import Foundation

public struct LSRulesCLIResult: Sendable {
    public var exitCode: Int32
    public var standardOutput: Data
    public var standardError: String
}

/// Implements `connection-policy lsrules validate|import|export`. It lives in the library so the command can be
/// tested without spawning a process; `PolicyCLI` only forwards its arguments. It reads and writes the files named on
/// the command line and nothing else.
public enum LSRulesCLI {
    public static let usage = """
        Usage:
          connection-policy lsrules validate FILE.lsrules [--allow-unknown] [--blocklist] [--strict]
          connection-policy lsrules import FILE.lsrules --group ID [--policy POLICY.json] [--strategy retain-existing|prefer-imported|replace-group]
                                        [--blocklist] [--allow-unknown] [--strict] [--output POLICY.json] [--report REPORT.json]
          connection-policy lsrules export --policy POLICY.json --group ID [--output FILE.lsrules] [--report REPORT.json]
                                        [--split-any-direction] [--short-form | --no-short-form] [--strict]

        validate  checks the file against the documented format and the PolicyCore model. Exit 0: valid. Exit 1: invalid.
        import    merges the file's rules into the group of a policy file (a new empty policy if none is given); prints the policy as JSON.
        export    writes one rule group of a policy file as .lsrules.
        --allow-unknown  ignore undocumented keys (they are still listed in the report) instead of rejecting the file.
        --blocklist      store denied-remote-* entries in a blocklist group instead of an ordinary group.
        --strict         fail (exit 1) if the report contains any lost information: unsupported or unknown fields, omitted rules.
        The report goes to standard error as text, and to --report as JSON. Nothing here changes Little Snitch or filters traffic.

        """

    public static func run(arguments: [String]) -> LSRulesCLIResult {
        do { return try execute(arguments) } catch let error as UsageError {
            return LSRulesCLIResult(exitCode: 2, standardOutput: Data(), standardError: "\(error.message)\n\n\(usage)")
        } catch { return LSRulesCLIResult(exitCode: 1, standardOutput: Data(), standardError: "\(error)\n") }
    }

    private struct UsageError: Error { var message: String }

    private struct Parsed {
        var positional: [String] = []
        var values: [String: String] = [:]
        var flags: Set<String> = []
    }

    private static func parse(_ arguments: ArraySlice<String>, valued: Set<String>, flags known: Set<String>) throws -> Parsed {
        var parsed = Parsed()
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            if valued.contains(argument) {
                guard let value = iterator.next() else { throw UsageError(message: "\(argument) needs a value") }
                guard parsed.values[argument] == nil else { throw UsageError(message: "\(argument) given twice") }
                parsed.values[argument] = value
            } else if known.contains(argument) {
                parsed.flags.insert(argument)
            } else if argument.hasPrefix("--") {
                throw UsageError(message: "Unknown option \(argument)")
            } else {
                parsed.positional.append(argument)
            }
        }
        return parsed
    }

    private static func execute(_ arguments: [String]) throws -> LSRulesCLIResult {
        guard arguments.count >= 1 else { throw UsageError(message: "Missing lsrules command") }
        let command = arguments[0]
        switch command {
        case "validate":
            let parsed = try parse(arguments.dropFirst(), valued: [], flags: ["--allow-unknown", "--blocklist", "--strict"])
            guard parsed.positional.count == 1 else { throw UsageError(message: "validate needs exactly one file") }
            let options = importOptions(parsed, groupID: "validation")
            let data = try read(parsed.positional[0])
            let validation = LSRulesImporter.validate(data, options: options)
            var text = ""
            if let report = validation.report {
                text +=
                    "valid: \(report.sourceRuleCount) rule(s) described, \(report.importedRuleCount) importable, \(report.skippedRuleCount) skipped\n"
                    + reportText(report.findings)
                if parsed.flags.contains("--strict"), report.hasLoss {
                    return LSRulesCLIResult(exitCode: 1, standardOutput: Data(), standardError: text + "strict: information would be lost\n")
                }
                return LSRulesCLIResult(exitCode: 0, standardOutput: Data("valid\n".utf8), standardError: text)
            }
            // Syntax errors surface as a single issue; model-level problems list every offending rule.
            text += "invalid:\n" + validation.issues.map { "  - \($0)" }.joined(separator: "\n") + "\n"
            return LSRulesCLIResult(exitCode: 1, standardOutput: Data(), standardError: text)

        case "import":
            let parsed = try parse(
                arguments.dropFirst(), valued: ["--group", "--policy", "--strategy", "--output", "--report"],
                flags: ["--allow-unknown", "--blocklist", "--strict"])
            guard parsed.positional.count == 1 else { throw UsageError(message: "import needs exactly one file") }
            guard let groupID = parsed.values["--group"], !groupID.isEmpty else { throw UsageError(message: "import needs --group") }
            let strategy: RuleImportStrategy
            switch parsed.values["--strategy"] ?? "retain-existing" {
            case "retain-existing": strategy = .retainExisting
            case "prefer-imported": strategy = .preferImported
            case "replace-group": strategy = .replaceGroup
            case let other: throw UsageError(message: "Unknown strategy \(other)")
            }
            let result = try LSRulesImporter.import(read(parsed.positional[0]), options: importOptions(parsed, groupID: groupID))
            let existing = try parsed.values["--policy"].map(readPolicy) ?? Policy(rules: [])
            let merged = try LSRulesImporter.apply(result, to: existing, strategy: strategy)
            let encoded = try encodePolicy(merged)
            var text =
                "imported \(result.report.importedRuleCount) of \(result.report.sourceRuleCount) rule(s) into group \(groupID) "
                + "(\(strategy.rawValue)); \(result.report.skippedRuleCount) skipped\n"
                + reportText(result.report.findings)
            try writeReport(result.report, parsed.values["--report"])
            if let output = parsed.values["--output"] {
                try encoded.write(to: URL(fileURLWithPath: output), options: .atomic)
                text += "wrote \(output)\n"
                return LSRulesCLIResult(exitCode: 0, standardOutput: Data(), standardError: text)
            }
            return LSRulesCLIResult(exitCode: 0, standardOutput: encoded, standardError: text)

        case "export":
            let parsed = try parse(
                arguments.dropFirst(), valued: ["--group", "--policy", "--output", "--report"],
                flags: ["--split-any-direction", "--short-form", "--no-short-form", "--strict"])
            guard parsed.positional.isEmpty else { throw UsageError(message: "export takes no positional arguments") }
            guard let groupID = parsed.values["--group"], let policyPath = parsed.values["--policy"] else {
                throw UsageError(message: "export needs --policy and --group")
            }
            guard !(parsed.flags.contains("--short-form") && parsed.flags.contains("--no-short-form")) else {
                throw UsageError(message: "--short-form and --no-short-form conflict")
            }
            let shortForm: Bool? = parsed.flags.contains("--short-form") ? true : (parsed.flags.contains("--no-short-form") ? false : nil)
            let options = LSRulesExportOptions(
                shortForm: shortForm, splitAnyDirection: parsed.flags.contains("--split-any-direction"), failOnLoss: parsed.flags.contains("--strict"))
            let result = try LSRulesExporter.export(readPolicy(policyPath), groupID: groupID, options: options)
            let text =
                "exported \(result.report.exportedRuleCount) rule(s) from group \(groupID); \(result.report.omittedRuleCount) omitted\n"
                + reportText(result.report.findings)
            try writeReport(result.report, parsed.values["--report"])
            if let output = parsed.values["--output"] {
                try result.data.write(to: URL(fileURLWithPath: output), options: .atomic)
                return LSRulesCLIResult(exitCode: 0, standardOutput: Data(), standardError: text + "wrote \(output)\n")
            }
            return LSRulesCLIResult(exitCode: 0, standardOutput: result.data, standardError: text)

        default:
            throw UsageError(message: "Unknown lsrules command \(command)")
        }
    }

    private static func importOptions(_ parsed: Parsed, groupID: String) -> LSRulesImportOptions {
        LSRulesImportOptions(
            groupID: groupID, unknownKeys: parsed.flags.contains("--allow-unknown") ? .reportAndIgnore : .reject,
            asBlocklistGroup: parsed.flags.contains("--blocklist"), failOnLoss: parsed.flags.contains("--strict"))
    }
    private static func reportText(_ findings: [LSRulesFinding]) -> String {
        findings.isEmpty ? "" : findings.map { "  \($0)" }.joined(separator: "\n") + "\n"
    }
    private static func read(_ path: String) throws -> Data {
        guard let data = FileManager.default.contents(atPath: path) else { throw PolicyError.invalid("Cannot read \(path)") }
        return data
    }
    private static func readPolicy(_ path: String) throws -> Policy {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try read(path)
        if let policy = try? decoder.decode(Policy.self, from: data) { return policy }
        struct Wrapper: Decodable { var policy: Policy }
        do { return try decoder.decode(Wrapper.self, from: data).policy } catch {
            throw PolicyError.invalid("\(path) is not a policy JSON file (neither a Policy nor an object with a \"policy\" member): \(error)")
        }
    }
    private static func encodePolicy(_ policy: Policy) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(policy) + Data("\n".utf8)
    }
    private static func writeReport<T: Encodable>(_ report: T, _ path: String?) throws {
        guard let path else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try (encoder.encode(report) + Data("\n".utf8)).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
