import Foundation
import Testing
@testable import PolicyCore

/// Lists taken out of all rules in pages and put back are what they were, in the order they had.
struct RuleRunTests {
    private static func list(_ group: String, _ numbers: Range<Int>) -> [Rule] {
        Array(BlocklistParser.rules(for: numbers.map { "n\($0).example" }, groupID: group))
    }
    private static func own(_ id: String) -> Rule { Rule(id: id, action: .allow, destination: Destination(.host, "\(id).example")) }

    /// Two lists in pieces between the user's own rules, one of them with short and long pieces.
    private static let rules =
        [own("first")] + list("ads", 0..<600) + [own("middle")] + list("short", 0..<3) + list("ads", 600..<605) + [own("other")]
        + list("ads", 605..<1_300) + [own("last")]

    @Test("every page size gives the list and its places back", arguments: [1, 7, 256, 599, 601, 5_000])
    func pagesGiveTheListBack(size: Int) throws {
        let all = RuleList(Self.rules)
        var runs: [RuleRun] = []
        for group in ["ads", "short"] {
            var pages: [RuleRun] = []
            while true {
                let page = all.runs(inGroup: group, skipping: pages.reduce(0) { $0 + $1.rules.count }, limit: size)
                let count = page.reduce(0) { $0 + $1.rules.count }
                #expect(count <= size)
                if count == 0 { break }
                pages += page
            }
            #expect(pages.flatMap { Array($0.rules) } == Self.rules.filter { $0.groupID == group })
            #expect(pages.allSatisfy { run in Array(all[run.start..<run.start + run.rules.count]) == Array(run.rules) })
            runs += pages
        }
        let whole = try #require(all.rules(outside: ["ads", "short"]).weaving(runs.shuffled()))
        #expect(Array(whole) == Self.rules)
    }

    @Test("a list that came in pages is one packed run again")
    func pagesAreJoined() throws {
        let all = RuleList([Self.own("first")] + Self.list("ads", 0..<3_000))
        let runs = stride(from: 0, to: 3_000, by: 700).flatMap { all.runs(inGroup: "ads", skipping: $0, limit: 700) }
        let whole = try #require(all.rules(outside: ["ads"]).weaving(runs))
        #expect(whole.packedRuns.map(\.entries.count) == [3_000])
        #expect(whole == all)
    }

    @Test("runs that do not fit are refused")
    func runsThatDoNotFitAreRefused() {
        let rest = RuleList([Self.own("first"), Self.own("last")])
        let entries = RuleList(Self.list("ads", 0..<5))
        #expect(rest.weaving([RuleRun(start: 1, rules: entries)])?.map(\.id).first == "first")
        #expect(rest.weaving([RuleRun(start: 3, rules: entries)]) == nil, "behind the end")
        #expect(rest.weaving([RuleRun(start: -1, rules: entries)]) == nil)
        #expect(rest.weaving([RuleRun(start: .min, rules: entries)]) == nil)
        #expect(rest.weaving([RuleRun(start: 0, rules: entries), RuleRun(start: 2, rules: entries)]) == nil, "two in one place")
    }
}
