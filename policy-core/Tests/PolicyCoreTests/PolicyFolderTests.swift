import Foundation
import Testing
@testable import PolicyCore

/// A policy file and its lists as one thing: read whole or not at all, and written so that it reads back the same.
struct PolicyFolderTests {
    private struct Unreadable: Error {}
    private let empty = Configuration(policy: Policy(rules: []))
    private let source = PolicyFile(
        mode: .enforce, profiles: [:],
        lists: [
            PolicyFile.List(id: "ads", path: "lists/ads.txt", format: .domains), PolicyFile.List(id: "trackers", path: "lists/trackers.txt", format: .domains)
        ], exceptions: [])
    private func folder(_ files: [String: String]) throws -> PolicyFolder {
        try PolicyFolder(source.serialized()) { path in
            guard let text = files[path] else { throw Unreadable() }
            return Data(text.utf8)
        }
    }

    @Test("a list that cannot be read leaves no folder to work with")
    func aListThatCannotBeReadLeavesNoFolder() {
        #expect(throws: Unreadable.self) { try folder(["lists/ads.txt": "ads.example\n"]) }
        #expect(throws: PolicyFileError.self) { try folder(["lists/ads.txt": "ads.example\n", "lists/trackers.txt": "# nothing\n"]) }
    }
    /// The lists' own files are called differently (`ads.txt` for `lists/ads.txt`), and nothing else may differ.
    private func sameNames(_ plan: PolicyFilePlan) -> Bool {
        plan.lists.count == 2 && plan.lists.allSatisfy { !$0.isNew && $0.added.isEmpty && $0.removed.isEmpty } && !plan.weakens && plan.newlyBlocked.isEmpty
    }

    @Test("what is written reads back with the same names, and the policy file is written last")
    func whatIsWrittenReadsBackWithTheSameNames() throws {
        let read = try folder(["lists/ads.txt": "ads.example\n", "lists/trackers.txt": "tracker.example\nads.example\n"])
        let applied = try read.plan(for: empty).applied(to: empty)
        let export = try PolicyFile.exporting((applied.policy.groups ?? []).map(\.id), of: applied)
        let files = export.files(as: "previous/policy.json")
        #expect(files.last?.path == "previous/policy.json" && files.dropLast().allSatisfy { $0.path.hasPrefix("previous/") })
        let again = try PolicyFolder(try #require(files.last).data) { path in try #require(files.first { $0.path == "previous/" + path }).data }
        #expect(sameNames(try again.plan(for: applied)))
        #expect(sameNames(try PolicyFolder(export).plan(for: applied)))
    }
    @Test("only what the change newly blocks counts as an effect, in the active profile")
    func onlyWhatTheChangeNewlyBlocksCounts() throws {
        var current = empty
        current.policy.rules = [Rule(id: "own", action: .deny, destination: Destination(.domain, "blocked.example"))]
        let plan = try folder(["lists/ads.txt": "ads.example\nblocked.example\n", "lists/trackers.txt": "tracker.example\n"]).plan(for: current)
        let hosts = ["www.ads.example", "blocked.example", "fine.example", "tracker.example"]
        #expect(try plan.newlyBlocked(among: hosts, in: current, profile: nil, now: Date(timeIntervalSince1970: 0)) == ["www.ads.example", "tracker.example"])
    }
    @Test("a list is written under the name people know, not under an ID")
    func aListIsWrittenUnderTheNamePeopleKnow() throws {
        var rule = Rule(id: "r", action: .deny, destination: Destination(.domain, "ads.example"))
        rule.groupID = "7F3A"
        let current = Configuration(policy: Policy(rules: [rule], groups: [RuleGroup(id: "7F3A", isBlocklist: true)]))
        #expect(try PolicyFile.exporting(["7F3A"], of: current, titles: ["7F3A": "My Ads"]).file.lists.map(\.path) == ["my-ads.txt"])
    }
}
