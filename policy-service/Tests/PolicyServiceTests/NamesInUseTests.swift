import Foundation
import Testing

@testable import PolicyService

struct NamesInUseTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("names belong to one program with its helper, for a day")
    func namesBelongToOneProgramWithItsHelperForADay() {
        var used = NamesInUse()
        let terminal = NamesInUse.User(process: "terminal", helper: "curl")
        used.record("a.example", by: terminal, at: start)
        used.record("b.example", by: terminal, at: start.addingTimeInterval(60))
        #expect(Set(used.names(by: terminal, now: start.addingTimeInterval(61))) == ["a.example", "b.example"])
        #expect(used.names(by: NamesInUse.User(process: "terminal", helper: "git"), now: start).isEmpty)
        #expect(used.names(by: NamesInUse.User(process: "other", helper: "curl"), now: start).isEmpty)
        #expect(used.names(by: terminal, now: start.addingTimeInterval(NameConfirmations.lifetime)) == ["b.example"])
        let unknown = NamesInUse.User(process: nil, helper: nil)
        used.record("a.example", by: unknown, at: start)
        #expect(used.names(by: unknown, now: start).isEmpty, "two unknown programs are not the same one")
    }

    @Test("both tables have an end, and the oldest go first")
    func bothTablesHaveAnEnd() {
        var used = NamesInUse()
        let browser = NamesInUse.User(process: "browser", helper: nil)
        for i in 0...NamesInUse.maximumNames { used.record("site\(i).example", by: browser, at: start.addingTimeInterval(Double(i))) }
        let kept = used.names(by: browser, now: start.addingTimeInterval(200))
        #expect(kept.count == NamesInUse.maximumNames * 3 / 4)
        #expect(kept.contains("site\(NamesInUse.maximumNames).example") && !kept.contains("site0.example"))
        for i in 0..<NamesInUse.maximumUsers {
            used.record("a.example", by: NamesInUse.User(process: "p\(i)", helper: nil), at: start.addingTimeInterval(300 + Double(i)))
        }
        let later = start.addingTimeInterval(2_000)
        #expect(used.names(by: browser, now: later).isEmpty)
        #expect(used.names(by: NamesInUse.User(process: "p\(NamesInUse.maximumUsers - 1)", helper: nil), now: later) == ["a.example"])
    }
}
