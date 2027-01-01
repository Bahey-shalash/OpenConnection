import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// A tool in a terminal is booked as the terminal, so a rule that names only the tool does not hold there. The command line says so.
@Suite struct InsideAnotherAppTests {
    private func run(_ arguments: [String], program: String) async -> String {
        let out = BufferSink()
        let err = BufferSink()
        let service = FakeService(configuration: sampleConfiguration())
        service.explanation = ExplainReply(
            revision: 7, activeProfileID: nil, mode: .interactive, lookup: nil, connection: ExplainedVerdict(action: .ask, reason: "r"),
            connectionOtherwise: nil, matching: [], exceptions: [], addressRulesChecked: false)
        service.proposalResult = RuleProposalResult(ruleID: "p", revision: 8)
        var env = makeEnvironment(
            service, files: MemoryFiles(), now: Date(timeIntervalSince1970: 1_800_000_000), origin: .direct,
            out: out, err: err, sleeps: SleepLog(), environment: [:])
        env.programIdentity = { _ in ProcessIdentity(path: program) }
        #expect(await CLI.run(arguments + ["--app", program], env: env) == 0, "\(err.text)")
        return out.text
    }

    @Test(
        "what is said about a tool tells that it does not hold inside another app, and about an app it does not",
        arguments: [["rule", "add", "deny", "203.0.113.9"], ["explain", "203.0.113.9"], ["propose-rule", "deny", "203.0.113.9"]])
    func saidForTools(arguments: [String]) async {
        #expect(await run(arguments, program: "/usr/bin/nc").contains("inside an app"))
        #expect(await !run(arguments, program: "/Applications/Example.app/Contents/MacOS/Example").contains("inside an app"))
    }
}
