import Foundation
import PolicyCore

struct Input: Decodable {
    var policy: Policy
    var flows: [Flow]
}

// `connection-policy lsrules ...` is the .lsrules import/export/validation interface.
// `connection-policy input.json` remains the synthetic flow evaluator.
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "lsrules" {
    let result = LSRulesCLI.run(arguments: Array(CommandLine.arguments.dropFirst(2)))
    FileHandle.standardOutput.write(result.standardOutput)
    FileHandle.standardError.write(Data(result.standardError.utf8))
    exit(result.exitCode)
}
if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "lsrules" {
    FileHandle.standardError.write(Data(LSRulesCLI.usage.utf8))
    exit(2)
}
do {
    guard CommandLine.arguments.count == 2 else {
        throw PolicyError.invalid(
            "Usage: connection-policy input.json (synthetic flow evaluation; does not filter traffic)\n       connection-policy lsrules "
                + "validate|import|export ... (run `connection-policy lsrules` for help)"
        )
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let input = try decoder.decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
    var engine = try PolicyEngine(policy: input.policy)
    let results = input.flows.map { engine.evaluate($0) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    FileHandle.standardOutput.write(try encoder.encode(results))
    FileHandle.standardOutput.write(Data("\n".utf8))
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
