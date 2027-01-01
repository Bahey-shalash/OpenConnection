import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// Every sequence of choices about one app, asked of the engine after each: the last one holds or says that it does not, reaches nothing else,
/// opens no list for good, leaves what held before once it has ended, changes no rule that is not its own and is undone in one step.
extension TemporaryVerdictsTests {
    private nonisolated static func problems(after sequence: [VerdictChoice], _ table: inout VerdictTable, _ judge: VerdictJudge) -> [String] {
        var problems: [String] = []
        for (index, choice) in sequence.enumerated() {
            let old = table.rules
            let claimed = table.make(choice)
            // What came before was checked as a sequence of its own.
            guard index == sequence.count - 1 else { continue }
            problems = judge.problems(choice, claimed: claimed, old: old, new: table.rules, policy: table.policy, at: VerdictTable.now)
        }
        return problems.map { "\(sequence.map(\.description).joined(separator: ", ")): \($0)" }
    }

    @Test("every pair of verdicts keeps its promises", arguments: VerdictChoice.verdicts)
    nonisolated func everyPairOfVerdictsKeepsItsPromises(_ first: VerdictChoice) {
        expectPromisesKept(first, then: VerdictChoice.verdicts, VerdictTable())
    }

    @Test("every pair of each kind keeps its promises for an app whose signature the filter has checked", arguments: VerdictChoice.kinds)
    nonisolated func everyPairKeepsItsPromisesForASeenApp(_ first: VerdictChoice) {
        expectPromisesKept(first, then: VerdictChoice.kinds, VerdictTable(isSeen: true))
        expectPromisesKept(first, then: VerdictChoice.kinds, VerdictTable(narrow: true, isSeen: true))
    }

    @Test("every pair of each kind keeps its promises beside a rule for one protocol", arguments: VerdictChoice.kinds)
    nonisolated func everyPairKeepsItsPromisesBesideARuleForOneProtocol(_ first: VerdictChoice) {
        expectPromisesKept(first, then: VerdictChoice.kinds, VerdictTable(narrow: true))
    }

    private nonisolated func expectPromisesKept(_ first: VerdictChoice, then seconds: [VerdictChoice], _ table: VerdictTable) {
        let judge = VerdictJudge()
        var alone = table
        var failures = Self.problems(after: [first], &alone, judge)
        for second in seconds {
            var table = alone
            let old = table.rules
            let claimed = table.make(second)
            let problems = judge.problems(second, claimed: claimed, old: old, new: table.rules, policy: table.policy, at: VerdictTable.now)
            failures += problems.map { "\(first), \(second): \($0)" }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(20).joined(separator: "\n"))")
    }

    /// One of each kind of verdict. All triples were run once through the store and passed; `OPENCONNECTION_EXHAUSTIVE=1` runs them again.
    @Test("every third verdict of each kind keeps its promises", arguments: VerdictChoice.kinds)
    nonisolated func everyThirdVerdictOfEachKindKeepsItsPromises(_ first: VerdictChoice) {
        let judge = VerdictJudge()
        var alone = VerdictTable()
        _ = alone.make(first)
        var failures: [String] = []
        for second in VerdictChoice.kinds {
            var both = alone
            _ = both.make(second)
            for third in VerdictChoice.kinds {
                var table = both
                let old = table.rules
                let claimed = table.make(third)
                let problems = judge.problems(third, claimed: claimed, old: old, new: table.rules, policy: table.policy, at: VerdictTable.now)
                failures += problems.map { "\(first), \(second), \(third): \($0)" }
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures:\n\(failures.prefix(20).joined(separator: "\n"))")
    }

    /// In pieces, each short enough to leave the main actor to the other tests in between.
    @Test("verdicts and the Apps page keep their promises in the store, beside rules that are not theirs", arguments: VerdictChoice.pages)
    func theAppsPageKeepsItsPromisesInTheStore(_ first: VerdictChoice) throws {
        let world = try VerdictWorld()
        world.explore([[first], VerdictChoice.all])
        #expect(world.failed == 0, "\(world.report)")
    }

    @Test("verdicts and the Apps page keep their promises in the store for an app whose signature the filter has checked", arguments: VerdictChoice.pages)
    func theAppsPageKeepsItsPromisesForASeenApp(_ first: VerdictChoice) throws {
        let world = try VerdictWorld(isSeen: true)
        world.explore([[first], VerdictChoice.kinds + VerdictChoice.pages])
        #expect(world.failed == 0, "\(world.report)")
    }

    @Test("each kind of verdict keeps its promises in the store, and after the Apps page blocked the app", arguments: VerdictChoice.kinds)
    func eachKindKeepsItsPromisesInTheStore(_ first: VerdictChoice) throws {
        let world = try VerdictWorld()
        world.explore([[first], VerdictChoice.kinds + VerdictChoice.pages])
        world.explore([[first], [.page(.block)], VerdictChoice.kinds])
        #expect(world.failed == 0, "\(world.report)")
    }

    /// Takes minutes, so it is asked for: `OPENCONNECTION_EXHAUSTIVE=1`, after a change to how verdicts are ranked.
    @Test(
        "every triple keeps its promises in the store", .enabled(if: ProcessInfo.processInfo.environment["OPENCONNECTION_EXHAUSTIVE"] == "1"),
        arguments: [false, true])
    func everyTripleKeepsItsPromisesInTheStore(isSeen: Bool) throws {
        // Without the rules that nothing may change, which only make the engine slower.
        let world = try VerdictWorld(withUntouchables: false, isSeen: isSeen)
        world.explore([VerdictChoice.all, VerdictChoice.all, VerdictChoice.all], once: true)
        #expect(world.failed == 0, "\(world.report)")
    }
}
