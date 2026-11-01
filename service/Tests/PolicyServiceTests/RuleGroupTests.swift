import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// The per-profile switch of a rule group on the wire.
struct RuleGroupTests {
    @Test("the per-profile switch of a group survives encoding")
    func theSettingSurvivesEncoding() throws {
        var group = RuleGroup(id: "g", isBlocklist: true)
        group.disabledInProfiles = ["work"]
        let decoded = try JSONDecoder().decode(RuleGroup.self, from: JSONEncoder().encode(group))
        #expect(decoded.disabledInProfiles == ["work"])
    }
}
