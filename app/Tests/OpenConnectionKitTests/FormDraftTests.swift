import PolicyCore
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

    @Test("a new profile starts with the answer in force, so that turning it on changes nothing unasked", arguments: OperationMode.allCases)
    func newProfileKeepsTheAnswerInForce(mode: OperationMode) throws {
        let graph = AppGraph.testing()
        graph.controls.operationMode = mode
        let form = graph.controls.newProfileForm
        #expect(form == NewProfileForm(mode: mode), "nothing else is filled in")
        let made = try graph.profiles.create(name: "Work", mode: form.mode)
        graph.controls.activateProfile(made.id)
        #expect(graph.controls.operationMode == mode)
    }

    @Test("a typed network name is added once, and an empty one is not")
    func aTypedNetworkNameIsAdded() {
        var form = NewProfileForm()
        form.newSSID = " Office "
        form.addTypedNetwork()
        #expect(form.networks == ["Office"] && form.newSSID.isEmpty)
        form.newSSID = "Office"
        form.addTypedNetwork()
        form.newSSID = "  "
        form.addTypedNetwork()
        #expect(form.networks == ["Office"])
    }
}
