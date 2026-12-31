import Foundation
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

    /// The file of a 150,000-name list was 45 MB: every name was written as a whole rule.
    @Test("a saved file with a long list stays small and brings the list back")
    func aSavedLongListStaysSmall() throws {
        let source = makeStore()
        let names = (0..<6_000).map { "n\($0).example" }.joined(separator: "\n")
        let list = try source.importBlocklist(Data(names.utf8), name: "Long").group.id
        try source.add(domainRule(.allow, "kept.example.com", id: "kept"))
        let backup = try source.exportBackup()
        #expect(backup.count < 3 * names.utf8.count)
        let target = makeStore()
        try target.repository.importBackup(backup)
        #expect(target.rules == source.rules)
        #expect(target.repository.rules(inGroup: list).count == 6_000)
        #expect(target.repository.groupName(list) == "Long")
    }
}
