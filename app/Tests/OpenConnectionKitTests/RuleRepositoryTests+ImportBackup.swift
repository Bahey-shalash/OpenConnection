import PolicyCore
import Testing
@testable import OpenConnectionKit

/// BUG-CFG-02: "Import App State" replaced rules and settings while rule editing was switched off.
extension RuleRepositoryTests {
    @Test("an import is refused while rule editing is off and changes nothing")
    func importIsRefusedWhileRuleEditingIsOffAndChangesNothing() throws {
        let source = makeStore()
        try source.add(domainRule(.deny, "imported.example.com", id: "imported"))
        let backup = try source.exportBackup()
        let locked = makeStore()
        try locked.add(domainRule(.allow, "kept.example.com", id: "kept"))
        locked.settings.security.allowRuleEditing = false
        #expect(locked.editingLocked)
        #expect(throws: StoreError.locked) { try locked.repository.importBackup(backup) }
        #expect(locked.rules.map(\.id) == ["kept"])
        #expect(!locked.settings.security.allowRuleEditing, "the lock cannot be lifted by the file")
    }

    @Test("an import still works while rule editing is on")
    func importStillWorksWhileRuleEditingIsOn() throws {
        let source = makeStore()
        try source.add(domainRule(.deny, "imported.example.com", id: "imported"))
        let target = makeStore()
        try target.repository.importBackup(try source.exportBackup())
        #expect(target.rules.map(\.id) == ["imported"])
    }
}
