import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// What is typed into the fields of the rule editor, against what the rule engine takes.
extension RuleDraftTests {
    private var start: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    @Test(
        "what the protocol fields allow can be saved, and what the engine would refuse is said beside them",
        arguments: [
            (Transport?.some(.tcp), "17", false), (.tcp, "6", true), (.tcp, "", true), (.udp, "6", false), (.udp, "17", true), (.icmp, "6", false),
            (.icmp, "1", true), (.other, "6", false), (.other, "47", true), (nil, "6", true), (nil, "", true)
        ])
    func protocolAndNumberFitTogether(transport: Transport?, number: String, fits: Bool) throws {
        var draft = RuleDraft(now: start)
        (draft.action, draft.transport, draft.customProtocolNumber) = (.deny, transport, number)
        #expect(draft.validate(now: start).filter { $0.severity == .error }.map(\.field) == (fits ? [] : ["Protocol"]))
        if fits { #expect(throws: Never.self) { try PolicyEngine(policy: Policy(rules: [draft.makeRule()])) } }
    }

    @Test("a path pasted with a space or a line end around it is taken, and one that is not absolute is not")
    func pastedPathIsTaken() throws {
        var draft = RuleDraft(now: start)
        draft.action = .deny
        draft.process.mode = .path
        draft.process.path = " /nowhere/tool\n"
        #expect(!draft.hasErrors)
        #expect(try draft.makeRule().process?.path == "/nowhere/tool")
        draft.process.path = " nowhere/tool"
        #expect(draft.hasErrors)
    }

    @Test("a rule that names no helper says that it holds with and without one, as the engine takes it")
    func noHelperMeansWithOrWithout() throws {
        #expect(IdentificationMode.any.helperTitle == "With or without")
        #expect(IdentificationMode.path.helperTitle == IdentificationMode.path.title)
        var draft = RuleDraft(now: start)
        draft.action = .deny
        let engine = try PolicyEngine(policy: Policy(rules: [draft.makeRule()]))
        var flow = Flow(
            id: "f", process: ProcessIdentity(path: "/bin/zsh"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.10",
            remotePort: 443, timestamp: start)
        #expect(engine.preview(flow).action == .deny)
        flow.helper = ProcessIdentity(path: "/usr/bin/curl")
        #expect(engine.preview(flow).action == .deny)
    }

    /// The mark is stored in English, because the list of these rules is found by it.
    @Test("the note of a rule from a question nobody answered reads in the app's language and keeps its mark", .shippedCatalogue("de"))
    func theMarkOfAnUnansweredQuestionIsTranslated() throws {
        var rule = Rule(id: "r", action: .deny, destination: Destination(.domain, "example.com"))
        rule.notes = "curl. " + RuleRepository.alertTimeoutMarker
        let shown = "curl. Automatisch angelegt, weil die Frage nicht rechtzeitig beantwortet wurde."
        #expect(rule.shownNotes == shown)
        var draft = RuleDraft(rule: rule, now: start)
        #expect(draft.notes == shown)
        #expect(try draft.makeRule().notes == rule.notes)
        draft.notes += " Mehr dazu."
        #expect(try draft.makeRule().notes == (rule.notes ?? "") + " Mehr dazu.")
    }
}
