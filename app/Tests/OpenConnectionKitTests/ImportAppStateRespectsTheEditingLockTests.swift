import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// BUG-CFG-02: "Import App State" replaced rules and settings while rule editing was switched off.
@MainActor final class ImportAppStateRespectsTheEditingLockTests: XCTestCase {
    func testImportIsRefusedWhileRuleEditingIsOffAndChangesNothing() throws {
        let source = makeStore()
        try source.add(domainRule(.deny, "imported.example.com", id: "imported"))
        let backup = try source.exportBackup()
        let locked = makeStore()
        try locked.add(domainRule(.allow, "kept.example.com", id: "kept"))
        locked.settings.security.allowRuleEditing = false
        XCTAssertTrue(locked.editingLocked)
        XCTAssertThrowsError(try locked.repository.importBackup(backup)) { XCTAssertEqual($0 as? StoreError, .locked) }
        XCTAssertEqual(locked.rules.map(\.id), ["kept"])
        XCTAssertFalse(locked.settings.security.allowRuleEditing, "the lock cannot be lifted by the file")
    }
    func testImportStillWorksWhileRuleEditingIsOn() throws {
        let source = makeStore()
        try source.add(domainRule(.deny, "imported.example.com", id: "imported"))
        let target = makeStore()
        try target.repository.importBackup(try source.exportBackup())
        XCTAssertEqual(target.rules.map(\.id), ["imported"])
    }
}
