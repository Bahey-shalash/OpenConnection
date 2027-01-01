import Foundation
import PolicyCore
import Testing

/// Rules made from a program's names, asked of the engine with the program as the filter reports it.
struct ProgramNamesTests {
    private static let path = "/Applications/App.app/Contents/MacOS/App"
    private func process(at path: String = path, signed: Bool) -> ProcessIdentity {
        ProcessIdentity(
            path: path, codeIdentifier: signed ? "com.example.app" : nil, teamIdentifier: signed ? "TEAM123456" : nil, signatureTrusted: signed ? true : nil)
    }
    private func answer(_ action: Action, _ names: ProgramNames, for process: ProcessIdentity) throws -> Action {
        var engine = try PolicyEngine(policy: Policy(rules: names.rules(from: Rule(id: "r", action: action)), mode: .interactive))
        let flow = Flow(
            id: "f", process: process, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 443,
            timestamp: Date(timeIntervalSince1970: 1))
        return engine.evaluate(flow).action
    }

    @Test("a block of a signed program holds without its signature and in another folder, an allow only with it")
    func aSignedProgram() throws {
        let names = ProgramNames(process(signed: true))
        for seen in [process(signed: true), process(signed: false), process(at: "/tmp/App", signed: true)] {
            #expect(try answer(.deny, names, for: seen) == .deny)
        }
        #expect(try answer(.deny, names, for: process(at: "/tmp/App", signed: false)) == .ask)
        #expect(try answer(.allow, names, for: process(signed: true)) == .allow)
        #expect(try answer(.allow, names, for: process(signed: false)) == .ask)
    }

    @Test(
        "a program without a signature that the filter can check is named by path alone, and the rule holds",
        arguments: [("com.example.app", "TEAM123456", false), ("app-5555", nil, true), (nil, nil, false), ("", "", true)] as [(String?, String?, Bool)])
    func aProgramWithoutADeveloper(identifier: String?, team: String?, isTrusted: Bool) throws {
        let names = ProgramNames(path: Self.path, codeIdentifier: identifier, teamIdentifier: team, isTrusted: isTrusted)
        #expect(names.signed == nil && names.rules(from: Rule(id: "r", action: .deny)).count == 1)
        for action in [Action.deny, .allow] { #expect(try answer(action, names, for: process(signed: false)) == action) }
    }
}
