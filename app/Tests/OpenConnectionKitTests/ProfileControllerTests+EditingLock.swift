import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The rule-editing lock and the profile-switching switch are separate: a profile is switched under one and edited under the other.
extension ProfileControllerTests {
    private func lockedStore() throws -> RuleStore {
        let store = makeStore()
        try store.addProfile(Profile(id: "p1", name: "Work"))
        store.settings.security.allowRuleEditing = false
        return store
    }

    /// Pins invariants.md F30: the profile controller checks `allowProfileSwitching`, not the rule lock.
    @Test("profile switching has its own switch, apart from the rule lock")
    func profileSwitchingHasItsOwnSwitchApartFromTheRuleLock() throws {
        let store = try lockedStore()
        let controller = ProfileController(store: store)
        #expect(throws: Never.self, "the rule lock does not stop a profile change") { try controller.activate("p1") }
        #expect(store.activeProfileID == "p1")
        store.settings.security.allowProfileSwitching = false
        #expect(throws: (any Error).self) { try controller.activate(nil) }
        #expect(store.activeProfileID == "p1")
    }

    /// Pins invariants.md F30 (BUG-MDL-15): adding or changing a profile is a rule edit, so it is refused while the lock is on,
    /// whatever the profile switching switch says.
    @Test("adding or changing a profile is refused while rule editing is locked")
    func addingOrChangingAProfileIsRefusedWhileRuleEditingIsLocked() throws {
        let store = try lockedStore()
        #expect(store.settings.security.allowProfileSwitching)
        #expect(throws: StoreError.locked) { try store.addProfile(Profile(id: "p2", name: "Home")) }
        #expect(throws: StoreError.locked) { try store.updateProfile(Profile(id: "p1", name: "Work", mode: .silentAllow)) }
        let controller = ProfileController(store: store)
        #expect(throws: StoreError.locked) { try controller.setMode(.silentAllow, for: "p1") }
        #expect(throws: StoreError.locked) { try controller.rename("p1", to: "Office") }
        #expect(store.profiles.map(\.id) == ["p1"])
        #expect(store.profiles.first?.name == "Work")
        #expect(store.profiles.first?.mode != .silentAllow)
        store.settings.security.allowRuleEditing = true
        #expect(throws: Never.self) { try store.addProfile(Profile(id: "p2", name: "Home")) }
        #expect(throws: Never.self) { try store.updateProfile(Profile(id: "p2", name: "Home 2")) }
    }
}
