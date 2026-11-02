import PolicyCore
import Testing

@testable import OpenConnectionKit

/// Who a rule is for, from the user ID it carries.
struct RuleOwnerKindTests {
    private let me = RuleListQueryFakes.me
    private func rule(_ id: String, user: UInt32? = nil) -> Rule { RuleListQueryFakes.rule(id, user: user) }

    @Test("the owner is the system for root, me for this user and anyone otherwise")
    func ownerIsTheSystemForRootMeForThisUserAndAnyoneOtherwise() {
        #expect(RuleOwnerKind.of(rule("a"), currentUserID: me) == .anyone)
        #expect(RuleOwnerKind.of(rule("a", user: 0), currentUserID: me) == .system)
        #expect(RuleOwnerKind.of(rule("a", user: me), currentUserID: me) == .me)
        #expect(RuleOwnerKind.of(rule("a", user: 502), currentUserID: me) == .anyone)
    }
}
