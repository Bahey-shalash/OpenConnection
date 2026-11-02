import PolicyCore
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// Expired temporary rules become suggestions and can be made permanent or dismissed.
extension RuleRepositoryTests {
    @Test("expired temporary rules become suggestions and can be made permanent")
    func expiredTemporaryRulesBecomeSuggestionsAndCanBeMadePermanent() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var r = domainRule(.allow, "temp.example.com", id: "t")
        r.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(60))
        try store.add(r)
        #expect(RuleQuery.rules(in: store.repository, item: .suggestion(.expiredTemporary)).isEmpty)
        clock.advance(by: 120)
        #expect(try store.removeExpiredRules() == 1)
        #expect(RuleQuery.rules(in: store.repository, item: .suggestion(.expiredTemporary)).map(\.id) == ["t"])
        #expect(store.rules.isEmpty)
        let permanent = try store.repository.makeExpiredPermanent("t")
        #expect(permanent.lifetime == nil)
        #expect(permanent.id != "t")
        #expect(store.rules.count == 1)
        #expect(store.expiredTemporary.isEmpty)
        #expect(throws: (any Error).self) { try store.repository.makeExpiredPermanent("t") }
        var r2 = domainRule(.deny, "x.example.com", id: "u")
        r2.lifetime = Lifetime(.untilDate, deadline: clock.now().addingTimeInterval(1))
        try store.add(r2)
        clock.advance(by: 5)
        _ = try store.removeExpiredRules()
        store.repository.dismissExpired("u")
        #expect(store.expiredTemporary.isEmpty)
    }
}
