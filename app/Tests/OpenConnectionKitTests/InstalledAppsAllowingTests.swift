import XCTest

@testable import OpenConnectionKit

/// BUG-CFG-05: a failure part way through "Allow Apps Already Installed" leaves only the apps without a rule in the sheet.
final class InstalledAppsAllowingTests: XCTestCase {
    private struct Refused: Error {}
    private func app(_ n: String, chosen: Bool = true) -> InstalledAppsSheet.Candidate {
        .init(id: n, name: n, executable: "/Applications/\(n).app/x", signature: nil, chosen: chosen)
    }
    func testAFailureAddsNothingAndKeepsEveryApp() {
        var attempts: [[String]] = []
        let outcome = InstalledAppsAllowing.run([app("A"), app("B"), app("C"), app("D", chosen: false)]) { chosen in
            attempts.append(chosen.map(\.id))
            throw Refused()
        }
        XCTAssertEqual(attempts, [["A", "B", "C"]], "one call with every ticked app")
        XCTAssertEqual(outcome.remaining.map(\.id), ["A", "B", "C", "D"])
        XCTAssertNotNil(outcome.error)
    }
    func testSuccessAddsEveryTickedAppOnce() {
        var added: [String] = []
        let outcome = InstalledAppsAllowing.run([app("A"), app("B", chosen: false), app("C")]) { added += $0.map(\.id) }
        XCTAssertEqual(added, ["A", "C"])
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.remaining.map(\.id), ["B"])
    }
}
