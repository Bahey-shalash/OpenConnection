import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// What the record of other programs says, and that every permission is explained.
@MainActor struct ProgramAccessTextTests {
    private func entry(
        _ operation: AgentOperation, _ origin: ClientOrigin = .terminal, changes: [String]? = nil, outcome: ProgramAccessEntry.Outcome = .done,
        permitted: ProgramAccessEntry.Permission? = nil
    ) -> ProgramAccessEntry {
        ProgramAccessEntry(time: 0, userID: 501, origin: origin, operation: operation, changes: changes, outcome: outcome, permitted: permitted)
    }

    @Test("a line names what the program did, not the call it made", .shippedCatalogue())
    func aLineNamesWhatWasDone() {
        #expect(entry(.proposeRule).title == "Suggest a rule")
        #expect(entry(.dnsLog).title == "Read your history")
        #expect(entry(.respond).title == "Answer your questions")
        #expect(entry(.updateSettings).title == "Change settings")
        #expect(entry(.configuration).title == "Look at the status")
        #expect(entry(.hide).title == "Something only this app may do")
    }

    @Test("a change is named after the kind that needs the most", .shippedCatalogue())
    func aChangeIsNamedAfterItsKinds() {
        #expect(entry(.updateConfiguration, changes: ["upsertRule", "deleteRule"]).title == "Change rules")
        #expect(entry(.updateConfiguration, changes: ["setActiveProfile"]).title == "Switch the profile")
        #expect(entry(.updateConfiguration, changes: ["setOperationMode", "upsertRule"]).title == "Change settings")
    }

    @Test("a refused call says who asked and that nothing happened", .shippedCatalogue())
    func aRefusedCallSaysSo() {
        #expect(entry(.updateConfiguration, outcome: .refused).detail.hasPrefix("Terminal · refused · "))
        #expect(entry(.proposeRule, .guiScripting).detail.hasPrefix("Script · "))
        #expect(!entry(.proposeRule).detail.contains("refused"))
    }

    @Test("what the owner switched is on record too", .shippedCatalogue())
    func whatTheOwnerSwitchedIsNamed() {
        var settings = ServiceSettings()
        #expect(entry(.updateSettings, .direct, permitted: .init(settings)).title == "You ended the access")
        settings.allowTerminalAccess = true
        settings.programAccessUntil = 3_600
        #expect(entry(.updateSettings, .direct, permitted: .init(settings)).title.hasPrefix("You gave access until "))
    }

    @Test("every permission has a title, an explanation and a reason of its own")
    func everyPermissionIsExplained() {
        let all = ProgramAccess.allCases
        for texts in [all.map(\.title), all.map(\.detail), all.map(\.reason)] { #expect(Set(texts).count == all.count && !texts.contains("")) }
        #expect(Set(ProgramAccessModel.Period.allCases.map(\.title)).count == ProgramAccessModel.Period.allCases.count)
    }
}
