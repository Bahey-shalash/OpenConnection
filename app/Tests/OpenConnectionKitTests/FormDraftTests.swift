import Testing

@testable import OpenConnectionKit

/// What was typed into a form for something new stays until it is made or given up.
@MainActor struct FormDraftTests {
    @Test("a closed form keeps what was typed, and an empty one keeps nothing")
    func keepsWhatWasTyped() {
        let draft = FormDraft<NewProfileForm>()
        var form = NewProfileForm()
        form.name = "Wo"
        draft.keep(form, isBlank: false)
        #expect(draft.kept?.name == "Wo")
        draft.keep(NewProfileForm(), isBlank: true)
        #expect(draft.kept == nil)
        draft.keep(form, isBlank: false)
        draft.clear()
        #expect(draft.kept == nil, "made or started over")
    }

    @Test("the drafts of the forms live as long as the app's Rules model")
    func draftsBelongToTheModel() {
        let graph = AppGraph.testing()
        var form = NewGroupForm()
        form.details = "half"
        graph.rulesScreen.newGroupDraft.keep(form, isBlank: false)
        #expect(graph.rulesScreen.newGroupDraft.kept == form)
        #expect(graph.rulesScreen.newRuleDraft.kept == nil)
    }
}
