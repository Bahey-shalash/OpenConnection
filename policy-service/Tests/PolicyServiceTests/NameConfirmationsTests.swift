import Foundation
import Testing

@testable import PolicyService

struct NameConfirmationsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Found in the test VM: macOS asked for the alias and for the name behind it separately, so an allowed site stayed blocked.
    @Test("an alias and the address behind it count together when they arrive in different answers, in either order")
    func anAliasAndItsAddressCountTogether() {
        for aliasFirst in [true, false] {
            var names = NameConfirmations()
            if aliasFirst { names.record(chain: ["www.example", "edge.cdn.example"], addresses: [], at: now) }
            names.record(chain: ["edge.cdn.example"], addresses: ["192.0.2.9"], at: now)
            if !aliasFirst { names.record(chain: ["www.example", "edge.cdn.example"], addresses: [], at: now) }
            #expect(names.confirms("www.example", at: "192.0.2.9", now: now))
            #expect(names.confirms("edge.cdn.example", at: "192.0.2.9", now: now))
            #expect(!names.confirms("www.example", at: "192.0.2.10", now: now))
            #expect(!names.confirms("other.example", at: "192.0.2.9", now: now), "another name on the same address stays unconfirmed")
        }
    }

    @Test("a new address behind a known alias counts, and a name that moved to another alias keeps the addresses it gave itself")
    func aliasesAreFollowedAndDirectAnswersStay() {
        var names = NameConfirmations()
        names.record(chain: ["www.example", "a.cdn.example"], addresses: ["192.0.2.1"], at: now)
        names.record(chain: ["a.cdn.example"], addresses: ["192.0.2.2"], at: now)
        #expect(names.confirms("www.example", at: "192.0.2.2", now: now))
        names.record(chain: ["www.example", "b.cdn.example"], addresses: ["192.0.2.3"], at: now)
        #expect(names.confirms("www.example", at: "192.0.2.1", now: now) && names.confirms("www.example", at: "192.0.2.3", now: now))
        #expect(!names.confirms("www.example", at: "192.0.2.2", now: now), "only the current alias is followed")
    }

    @Test("aliases that lead in a circle or through too many names confirm nothing")
    func endlessAliasesEnd() {
        var names = NameConfirmations()
        names.record(chain: ["a.example", "b.example"], addresses: [], at: now)
        names.record(chain: ["b.example", "a.example"], addresses: [], at: now)
        #expect(!names.confirms("a.example", at: "192.0.2.9", now: now))
        for hop in 0..<20 { names.record(chain: ["n\(hop).example", "n\(hop + 1).example"], addresses: [], at: now) }
        names.record(chain: ["n20.example"], addresses: ["192.0.2.9"], at: now)
        #expect(names.confirms("n4.example", at: "192.0.2.9", now: now) && !names.confirms("n3.example", at: "192.0.2.9", now: now))
    }

    @Test("an address gives the names programs asked for, latest first, and leaves out alias targets and old answers")
    func anAddressGivesTheNamesThatLeadToIt() {
        var names = NameConfirmations()
        names.record(chain: ["old.example"], addresses: ["192.0.2.9"], at: now)
        let later = now.addingTimeInterval(NameConfirmations.lifetime - 60)
        names.record(chain: ["www.example", "edge.cdn.example"], addresses: ["192.0.2.9"], at: later)
        names.record(chain: ["shop.example", "edge.cdn.example"], addresses: [], at: later.addingTimeInterval(1))
        names.record(chain: ["other.example"], addresses: ["192.0.2.10"], at: later)
        #expect(names.names(at: "192.0.2.9", now: later.addingTimeInterval(2)) == ["shop.example", "www.example", "old.example"])
        #expect(names.names(at: "192.0.2.9", now: later.addingTimeInterval(120)) == ["shop.example", "www.example"])
        names.record(chain: ["shop.example", "elsewhere.example"], addresses: [], at: later.addingTimeInterval(3))
        #expect(names.names(at: "192.0.2.9", now: later.addingTimeInterval(120)) == ["www.example"], "the site moved to another alias")
        #expect(names.names(at: "192.0.2.11", now: later).isEmpty)
        for index in 0..<100 { names.record(chain: ["s\(index).example"], addresses: ["192.0.2.9"], at: later.addingTimeInterval(4 + Double(index))) }
        let many = names.names(at: "192.0.2.9", now: later.addingTimeInterval(200))
        #expect(many.count == NameConfirmations.maximumNames && many.first == "s99.example")
    }

    @Test("an answer counts for a day, and a full table gives up its oldest quarter")
    func answersEndAndTheTableIsBounded() {
        var names = NameConfirmations()
        names.record(chain: ["www.example", "edge.example"], addresses: [], at: now)
        names.record(chain: ["edge.example"], addresses: ["192.0.2.9"], at: now.addingTimeInterval(60))
        #expect(names.confirms("www.example", at: "192.0.2.9", now: now.addingTimeInterval(NameConfirmations.lifetime - 1)))
        #expect(!names.confirms("www.example", at: "192.0.2.9", now: now.addingTimeInterval(NameConfirmations.lifetime)), "the alias is a day old")
        for index in 0..<NameConfirmations.maximumEntries {
            names.record(chain: ["s\(index).example"], addresses: ["192.0.2.1"], at: now.addingTimeInterval(61 + Double(index) / 1_000))
        }
        let later = now.addingTimeInterval(100)
        #expect(!names.confirms("edge.example", at: "192.0.2.9", now: later) && !names.confirms("s0.example", at: "192.0.2.1", now: later))
        #expect(names.confirms("s\(NameConfirmations.maximumEntries - 1).example", at: "192.0.2.1", now: later))
        #expect(names.names(at: "192.0.2.9", now: later).isEmpty, "what the table gave up is not given for its address either")
    }
}
