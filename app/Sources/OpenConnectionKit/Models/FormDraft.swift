import Foundation
import PolicyCore

/// What was typed into a form that makes something new. It is kept while the app runs, so that Escape or a closed window loses nothing: the
/// form brings it back at its next opening. Making the thing, or "Start Over", clears it.
@MainActor final class FormDraft<Value> {
    private(set) var kept: Value?
    /// A form as empty as it opens holds nothing worth bringing back.
    func keep(_ value: Value, isBlank: Bool) { kept = isBlank ? nil : value }
    func clear() { kept = nil }
}

/// What the "New Profile" sheet asks for.
struct NewProfileForm: Codable, Equatable {
    var name = ""
    var mode = OperationMode.interactive
    var active = false
    var networks: [String] = []
    var newSSID = ""

    /// Adds the network whose name is typed. The sheet does it for "Add", and for "Create Profile" when a typed name still waits: a profile
    /// without it would never turn on by itself.
    mutating func addTypedNetwork() {
        let name = newSSID.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if !networks.contains(name) { networks.append(name) }
        newSSID = ""
    }
}

extension QuickControls {
    /// An untouched "New Profile" sheet. It starts with the answer in force, so that a person who only types a name keeps what they have.
    var newProfileForm: NewProfileForm { NewProfileForm(mode: operationMode) }
}

/// What the "New Rule Group" sheet asks for.
struct NewGroupForm: Codable, Equatable {
    var name = ""
    var details = ""
    var active = true
}
