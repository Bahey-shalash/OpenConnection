import PolicyCore
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// The Redundant list must never offer the copy in force: of identical rules, the enabled copy is kept.
extension RuleQueryTests {
    private func redundantIDs(_ store: RuleStore) -> [String] {
        RuleQuery.rules(in: store.repository, item: .maintenance(.redundant), unusedPeriod: .week, fileExists: { _ in true }).map(\.id).sorted()
    }

    @Test("an older switched-off copy is listed, never the newer enabled copy in force")
    func olderSwitchedOffCopyIsListedNotTheEnabledOne() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var off = domainRule(.allow, "off.example.com", id: "old-off")
        off.enabled = false
        try store.add(off)
        clock.advance(by: 10)
        try store.add(domainRule(.allow, "off.example.com", id: "new-on"))
        #expect(redundantIDs(store) == ["old-off"], "the enabled copy is the one in force; removing the switched-off copy changes nothing")
    }

    @Test("of two identical enabled copies, only the newer is listed")
    func ofTwoIdenticalEnabledCopiesOnlyTheNewerIsListed() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        try store.add(domainRule(.allow, "twice.example.com", id: "first"))
        clock.advance(by: 10)
        try store.add(domainRule(.allow, "twice.example.com", id: "second"))
        #expect(redundantIDs(store) == ["second"])
    }

    @Test("of two identical switched-off copies, only the newer is listed")
    func ofTwoIdenticalSwitchedOffCopiesOnlyTheNewerIsListed() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var first = domainRule(.allow, "off-twice.example.com", id: "first")
        first.enabled = false
        try store.add(first)
        clock.advance(by: 10)
        var second = domainRule(.allow, "off-twice.example.com", id: "second")
        second.enabled = false
        try store.add(second)
        #expect(redundantIDs(store) == ["second"], "one switched-off copy is kept, as before")
    }
}
