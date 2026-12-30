import PolicyCore
import Testing

@testable import OpenConnectionKit

/// BUG-CFG-01: finishing or skipping the tour used to write Silent Allow whenever the mode page had been passed.
@MainActor struct TourPresetChoiceTests {
    private let graph = AppGraph.testing()
    private var repository: RuleRepository { graph.store.repository }

    @Test("going on without a pick keeps what is set", arguments: [OperationMode.interactive, .silentAllow, .silentDeny])
    func goingOnWithoutAPickKeepsWhatIsSet(mode: OperationMode) {
        repository.settings.general.welcomeShown = true
        repository.mode = mode
        var choice = TourPresetChoice()
        choice.make(in: repository, history: graph.history)
        #expect(repository.mode == mode, "\(mode) must survive a tour that never chose a preset")
        #expect(graph.history.undoName == nil)
    }

    @Test("the page shows the preset in force until the person picks one")
    func pageShowsThePresetInForceUntilThePersonPicksOne() {
        var choice = TourPresetChoice()
        #expect(choice.selected(current: .strict) == .strict)
        #expect(choice.selected(current: nil) == nil)
        choice.pick(.balanced)
        #expect(choice.selected(current: .strict) == .balanced)
    }

    @Test("a fresh Mac is asked, and the choice counts")
    func freshMacIsAskedAndTheChoiceCounts() {
        var choice = TourPresetChoice()
        #expect(choice.isOffered(by: repository))
        choice.pick(.strict)
        #expect(repository.preset == nil, "a tick alone changes nothing")
        choice.make(in: repository, history: graph.history)
        #expect(repository.preset == .strict)
        #expect(choice.isOffered(by: repository), "the step does not vanish because it was answered")
    }

    @Test("someone with rules is not asked, and what is ticked changes nothing for them")
    func someoneWithRulesIsNotAsked() throws {
        repository.mode = .interactive
        try repository.add(domainRule(.deny, "a.example", id: "a"))
        var choice = TourPresetChoice()
        #expect(!choice.isOffered(by: repository))
        // The service with these rules answered only after the page came up.
        choice.pick(.strict)
        choice.make(in: repository, history: graph.history)
        #expect(repository.mode == .interactive)
        #expect(repository.rules.map(\.id) == ["a"])
    }
}
