import Testing
@testable import OpenConnectionKit

/// BUG-CFG-05: a failure part way through "Allow Apps Already Installed" leaves only the apps without a rule in the sheet.
struct InstalledAppsAllowingTests {
    private struct Refused: Error {}
    private func app(_ n: String, chosen: Bool = true) -> InstalledAppsSheet.Candidate {
        .init(id: n, name: n, executable: "/Applications/\(n).app/x", signature: nil, chosen: chosen)
    }

    @Test("a failure adds nothing and keeps every app")
    func failureAddsNothingAndKeepsEveryApp() {
        var attempts: [[String]] = []
        let outcome = InstalledAppsAllowing.run([app("A"), app("B"), app("C"), app("D", chosen: false)]) { chosen in
            attempts.append(chosen.map(\.id))
            throw Refused()
        }
        #expect(attempts == [["A", "B", "C"]], "one call with every ticked app")
        #expect(outcome.remaining.map(\.id) == ["A", "B", "C", "D"])
        #expect(outcome.error != nil)
    }

    @Test("success adds every ticked app once")
    func successAddsEveryTickedAppOnce() {
        var added: [String] = []
        let outcome = InstalledAppsAllowing.run([app("A"), app("B", chosen: false), app("C")]) { added += $0.map(\.id) }
        #expect(added == ["A", "C"])
        #expect(outcome.error == nil)
        #expect(outcome.remaining.map(\.id) == ["B"])
    }
}
