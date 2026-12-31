import Testing

@testable import OpenConnectionKit

/// When a fresh copy of the app is worth the change.
struct RenewalPolicyTests {
    private func megabytes(_ count: UInt64) -> UInt64 { count << 20 }

    @Test("the footprint after a map is worth it, a little growth is not")
    func theFootprintAfterAMapIsWorthIt() {
        var policy = RenewalPolicy()
        policy.measured(fresh: megabytes(24))
        #expect(policy.isWorthIt(at: megabytes(115)))
        #expect(!policy.isWorthIt(at: megabytes(35)))
    }

    @Test("a start with a window has no measured figure and goes by the assumed one")
    func aStartWithAWindowGoesByTheAssumedFigure() {
        #expect(RenewalPolicy().isWorthIt(at: megabytes(115)))
        #expect(!RenewalPolicy().isWorthIt(at: megabytes(39)))
    }

    @Test("long blocklists make every start large, which no renewal helps")
    func longBlocklistsMakeEveryStartLarge() {
        var policy = RenewalPolicy()
        policy.measured(fresh: megabytes(200))
        #expect(!policy.isWorthIt(at: megabytes(210)))
    }

    @Test("a renewal that brought nothing is the last one")
    func aRenewalThatBroughtNothingIsTheLastOne() {
        var policy = RenewalPolicy()
        policy.before = megabytes(115)
        policy.measured(fresh: megabytes(110))
        #expect(policy.lastOneFailed)
        #expect(!policy.isWorthIt(at: megabytes(400)))
        policy.measured(fresh: megabytes(24))
        #expect(!policy.lastOneFailed)
        #expect(policy.isWorthIt(at: megabytes(115)))
    }
}
