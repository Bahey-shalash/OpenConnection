import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The filter of the rules list: each set restricts by its own measure, and an empty filter is not active.
struct RuleFilterTests {
    private let me = RuleListQueryFakes.me
    private func rule(
        _ id: String, action: Action = .allow, path: String? = nil, user: UInt32? = nil, direction: Direction? = nil, kind: DestinationKind? = nil
    ) -> Rule {
        RuleListQueryFakes.rule(id, action: action, path: path, user: user, direction: direction, kind: kind)
    }

    @Test("the filter offers the decisions that no capsule shows")
    func filterOffersWhatNoCapsuleShows() {
        #expect(RuleFilter.verdictChoices(in: .all) == [.allow])
        #expect(RuleFilter.verdictChoices(in: .denied).isEmpty)
        #expect(RuleFilter.verdictChoices(in: .temporary) == [.allow, .deny])
        #expect(RuleFilter.verdictChoices(in: .group("g")) == [.allow, .deny])
    }

    @Test("an empty filter matches everything and is not active")
    func emptyFilterMatchesEverythingAndIsNotActive() {
        let filter = RuleFilter()
        #expect(!filter.isActive)
        #expect(filter.matches(rule("a", action: .deny, user: 0), currentUserID: me))
    }

    @Test("each filter restricts by its own set")
    func eachFilterRestrictsByItsOwnSet() {
        var filter = RuleFilter()
        filter.verdicts = [.deny]
        #expect(filter.isActive)
        #expect(!filter.matches(rule("a", action: .allow), currentUserID: me))
        #expect(filter.matches(rule("a", action: .deny), currentUserID: me))

        filter = RuleFilter()
        filter.directions = [.incoming]
        #expect(!filter.matches(rule("a", direction: .outgoing), currentUserID: me))
        #expect(filter.matches(rule("a", direction: .incoming), currentUserID: me))
        #expect(filter.matches(rule("a"), currentUserID: me), "a rule for both directions stays")

        filter = RuleFilter()
        filter.owners = [.me]
        #expect(filter.matches(rule("a", user: me), currentUserID: me))
        #expect(!filter.matches(rule("a", user: 0), currentUserID: me))

        filter = RuleFilter()
        filter.processKinds = [.macOS]
        #expect(filter.matches(rule("a", path: "/usr/bin/x"), currentUserID: me))
        #expect(!filter.matches(rule("a"), currentUserID: me), "a rule with no program has no kind")
    }

    @Test("the address filter also keeps ranges")
    func addressFilterAlsoKeepsRanges() {
        var filter = RuleFilter()
        filter.servers = [.ip]
        #expect(filter.matches(rule("a", kind: .cidr), currentUserID: me))
        #expect(filter.matches(rule("a", kind: .ip), currentUserID: me))
        #expect(!filter.matches(rule("a", kind: .domain), currentUserID: me))
        #expect(!filter.matches(rule("a"), currentUserID: me), "no destination counts as any")
        filter.servers = [.any]
        #expect(filter.matches(rule("a"), currentUserID: me))
    }
}
