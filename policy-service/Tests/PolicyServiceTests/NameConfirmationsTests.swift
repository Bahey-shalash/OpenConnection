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

    /// The answers kept from before a restart of the service are told again while new ones come in.
    @Test("an older answer that is told again does not replace a newer one")
    func anOlderAnswerDoesNotReplaceANewerOne() {
        var names = NameConfirmations()
        names.record(chain: ["www.example", "new.cdn.example"], addresses: ["192.0.2.2"], at: now)
        let earlier = now.addingTimeInterval(60 - NameConfirmations.lifetime)
        names.record(chain: ["www.example", "old.cdn.example"], addresses: ["192.0.2.1", "192.0.2.2"], at: earlier, isRetold: true)
        names.record(chain: ["new.cdn.example"], addresses: ["192.0.2.3"], at: now)
        #expect(names.confirms("www.example", at: "192.0.2.3", now: now), "the newer alias is still followed")
        #expect(names.names(at: "192.0.2.3", now: now) == ["www.example"])
        #expect(names.confirms("www.example", at: "192.0.2.2", now: now.addingTimeInterval(120)), "the newer answer still counts for its day")
        #expect(names.confirms("www.example", at: "192.0.2.1", now: now), "what only the older answer says counts too")
        names.record(chain: ["www.example", "next.cdn.example"], addresses: [], at: earlier)
        names.record(chain: ["next.cdn.example"], addresses: ["192.0.2.4"], at: earlier)
        #expect(names.confirms("www.example", at: "192.0.2.4", now: earlier), "a new answer counts after the clock was set back")
    }

    @Test("a newer answer replaces an older one that was told again after a restart", arguments: [false, true])
    func aNewerAnswerReplacesAnOlderOneToldAgain(isRetold: Bool) {
        var names = NameConfirmations()
        let earlier = now.addingTimeInterval(60 - NameConfirmations.lifetime)
        names.record(chain: ["old.cdn.example"], addresses: ["192.0.2.1"], at: earlier, isRetold: true)
        names.record(chain: ["www.example", "old.cdn.example"], addresses: ["192.0.2.2"], at: earlier, isRetold: true)
        #expect(names.confirms("www.example", at: "192.0.2.1", now: now))
        names.record(chain: ["www.example", "new.cdn.example"], addresses: ["192.0.2.2"], at: now, isRetold: isRetold)
        #expect(!names.confirms("www.example", at: "192.0.2.1", now: now), "the site has left the old alias")
        #expect(names.names(at: "192.0.2.1", now: now) == ["old.cdn.example"])
        #expect(names.confirms("www.example", at: "192.0.2.2", now: now.addingTimeInterval(120)), "the address counts from the newer answer on")
    }

    /// The address may belong to another site long before a clock that ran a month ahead has caught up with the answer.
    @Test("an answer from before the clock was set back counts for a day at most, and a small correction changes nothing")
    func anAnswerFromTheFutureEnds() {
        var names = NameConfirmations()
        var used = NamesInUse()
        var aliases = ObservedAliases()
        let user = NamesInUse.User(process: "browser", helper: nil)
        names.record(chain: ["www.example", "edge.example"], addresses: ["192.0.2.9"], at: now)
        used.record("www.example", by: user, at: now)
        aliases.record(["edge.example"], of: "www.example", userID: 501, at: now)
        for (setBack, counts) in [(5.0, true), (30 * 86_400, false)] {
            let then = now.addingTimeInterval(-setBack)
            #expect(names.confirms("www.example", at: "192.0.2.9", now: then) == counts)
            #expect(names.names(at: "192.0.2.9", now: then).isEmpty != counts)
            #expect(used.names(by: user, now: then).isEmpty != counts)
            #expect((aliases.aliases(of: "www.example", userID: 501, now: then) != nil) == counts)
        }
        names.record(chain: ["other.example"], addresses: ["192.0.2.10"], at: now.addingTimeInterval(-30 * 86_400))
        #expect(names.held.places == 1, "what counts no longer is not kept")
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

    @Test("answers past their day are thrown out as later ones come in, and nothing that still counts goes with them")
    func oldAnswersLeave() {
        var names = NameConfirmations()
        for index in 0..<100 { names.record(chain: ["s\(index).example", "e\(index).example"], addresses: ["192.0.2.1"], at: now) }
        names.record(chain: ["kept.example", "edge.example"], addresses: ["192.0.2.2"], at: now.addingTimeInterval(1))
        let day = NameConfirmations.lifetime
        // A moment before the first answers end, all are held.
        names.record(chain: ["a.example"], addresses: ["192.0.2.3"], at: now.addingTimeInterval(day - 1))
        #expect(names.held == (203, 101))
        #expect(names.confirms("s0.example", at: "192.0.2.1", now: now.addingTimeInterval(day - 1)))
        // The next sweep is an interval after the last one.
        let later = now.addingTimeInterval(day - 1 + NameConfirmations.sweepInterval)
        names.record(chain: ["b.example"], addresses: ["192.0.2.3"], at: later)
        #expect(names.held == (2, 0))
        #expect(names.names(at: "192.0.2.3", now: later) == ["b.example", "a.example"])
        #expect(names.names(at: "192.0.2.1", now: later).isEmpty && !names.confirms("s0.example", at: "192.0.2.1", now: later))
    }

    @Test("a sweep keeps what has not ended, with its aliases and the names of its address")
    func aSweepKeepsWhatStillCounts() {
        var names = NameConfirmations()
        names.record(chain: ["old.example"], addresses: ["192.0.2.9"], at: now)
        let day = NameConfirmations.lifetime
        names.record(chain: ["www.example", "edge.example"], addresses: [], at: now.addingTimeInterval(day - 10))
        names.record(chain: ["edge.example"], addresses: ["192.0.2.9"], at: now.addingTimeInterval(day - 10))
        // An answer told again is dated before the last sweep, and a fresh one follows it.
        names.record(chain: ["told.example"], addresses: ["192.0.2.9"], at: now.addingTimeInterval(day - 500))
        let later = now.addingTimeInterval(day + NameConfirmations.sweepInterval)
        names.record(chain: ["other.example"], addresses: ["192.0.2.10"], at: later)
        #expect(names.held == (3, 1))
        #expect(names.confirms("www.example", at: "192.0.2.9", now: later) && names.confirms("told.example", at: "192.0.2.9", now: later))
        #expect(names.names(at: "192.0.2.9", now: later) == ["www.example", "told.example"])
    }
}
