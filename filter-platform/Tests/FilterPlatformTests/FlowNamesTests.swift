import Foundation
import Testing

@testable import FilterPlatform

@Suite struct FlowNamesTests {
    @Test("a connection keeps macOS's identifier, and one that gets a used identifier has a new name")
    func aUsedIdentifierGetsANewName() {
        var names = FlowNames()
        let id = UUID()
        let first = names.add(id) { _ in false }
        #expect(first.name == id && first.earlier == nil)
        let second = names.add(id) { _ in false }
        #expect(second.name != id && second.earlier == id)
        #expect(names.name(of: id) == second.name)
        let third = names.add(id) { _ in false }
        #expect(third.earlier == second.name && third.name != second.name)
    }

    @Test("the oldest identifier is forgotten first, but not the one of an open connection")
    func theOldestClosedIdentifierIsForgottenFirst() {
        var names = FlowNames(capacity: 3)
        let ids = (0..<5).map { _ in UUID() }
        for id in ids { _ = names.add(id) { $0 == ids[0] } }
        #expect(names.add(ids[0]) { _ in false }.earlier == ids[0], "open, so still known")
        #expect(names.add(ids[1]) { _ in false }.earlier == nil, "forgotten")
    }
}
