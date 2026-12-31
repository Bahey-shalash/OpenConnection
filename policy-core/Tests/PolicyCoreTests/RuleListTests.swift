import CryptoKit
import Foundation
import Testing
@testable import PolicyCore

/// `RuleList` is an array of rules for everybody who uses it, whatever is packed inside. Every test makes the same change to a real array.
struct RuleListTests {
    private static func entry(_ number: Int, _ group: String = "ads") -> Rule {
        let destination =
            switch number % 10 {
            case 0: Destination(.host, "h\(number).example")
            case 1: Destination(.ip, "10.0.\(number >> 8 & 255).\(number & 255)")
            case 2: Destination(.cidr, "2001:db8:\(String(number, radix: 16))::/48")
            default: Destination(.domain, "n\(number).example")
            }
        var rule = Rule(id: number % 97 == 0 ? "own-\(number)" : "e\(number)", action: .deny, destination: destination)
        if number % 5 != 0 {
            let kind: RuleIdentity.ListEntryKind = destination.kind == .host || destination.kind == .domain ? .domain : .address
            rule.id = RuleIdentity.listEntry(groupID: group, kind: kind, value: destination.value ?? "")
        }
        rule.groupID = group
        rule.enabled = [nil, true, false][number % 3]
        return rule
    }
    private static func own(_ id: String) -> Rule {
        var rule = Rule(id: id, action: .allow, destination: Destination(.any))
        rule.notes = "mine"
        return rule
    }
    /// Rules of the user's own around two long lists and a short one.
    private static let rules: [Rule] =
        [own("first")] + (0..<700).map { entry($0) } + [own("middle"), own("other")] + (0..<400).map { entry(1_000 + $0, "more") }
        + (0..<20).map { entry(2_000 + $0, "short") } + [own("last")]

    @Test("an ID and a packed entry can be read without making the rule")
    func readsWithoutMakingTheRule() {
        let list = RuleList(Self.rules)
        var packed = 0
        for (place, rule) in Self.rules.enumerated() {
            #expect(list.id(at: place) == rule.id)
            guard let entry = list.packedEntry(at: place) else { continue }
            packed += 1
            var made = Rule(id: rule.id, action: .deny, destination: Destination(entry.kind, entry.value))
            (made.enabled, made.groupID) = (entry.enabled, entry.groupID)
            #expect(made == rule)
        }
        #expect(packed == 1_100, "the two long runs")
    }

    /// Everything that can be asked, against the array.
    private func expectSame(_ list: RuleList, _ rules: [Rule], _ comment: Comment, _ location: SourceLocation = #_sourceLocation) {
        #expect(Array(list) == rules, comment, sourceLocation: location)
        #expect(list.count == rules.count && list.indices.allSatisfy { list[$0] == rules[$0] }, comment, sourceLocation: location)
        #expect(list == RuleList(rules) && RuleList(rules) == list, comment, sourceLocation: location)
        #expect(
            list.countsByGroup == Dictionary(grouping: rules.filter { $0.groupID != nil }) { $0.groupID ?? "" }.mapValues(\.count), comment,
            sourceLocation: location)
        #expect(list.switchedOffIDs == Set(rules.filter { $0.enabled == false }.map(\.id)), comment, sourceLocation: location)
        #expect(Array(list.rules(inGroup: "ads")) == rules.filter { $0.groupID == "ads" }, comment, sourceLocation: location)
        for id in ["first", "last", "missing", Self.entry(7).id, Self.entry(5).id, Self.entry(1_033, "more").id] {
            #expect(list.position(ofID: id) == rules.firstIndex { $0.id == id }, comment, sourceLocation: location)
            #expect(list.rule(id) == rules.first { $0.id == id }, comment, sourceLocation: location)
        }
    }

    @Test("long lists are packed and read back as they were")
    func longListsArePacked() {
        let list = RuleList(Self.rules)
        #expect(list.packedRuns.map(\.entries.count) == [700, 400])
        #expect(list.packedRuns.map(\.start) == [1, 703])
        #expect(list.individual.count == 24)
        expectSame(list, Self.rules, "as made")
    }

    @Test("changes of every kind give what they give in an array")
    func changesAreThoseOfAnArray() {
        var list = RuleList(Self.rules)
        var rules = Self.rules
        func change(_ comment: Comment, _ edit: (inout RuleList) -> Void, _ same: (inout [Rule]) -> Void) {
            let old = list
            edit(&list)
            same(&rules)
            expectChangesFound(old, list, comment)
            expectSame(list, rules, comment)
        }
        change("switch", { $0[5].enabled = false }, { $0[5].enabled = false })
        change("an entry becomes another rule", { $0[9].notes = "why" }, { $0[9].notes = "why" })
        change("another name", { $0[300].destination?.value = "new.example" }, { $0[300].destination?.value = "new.example" })
        change("remove", { $0.remove(at: 20) }, { $0.remove(at: 20) })
        change("remove a part over the border", { $0.removeSubrange(690..<720) }, { $0.removeSubrange(690..<720) })
        change("insert", { $0.insert(Self.own("new"), at: 40) }, { $0.insert(Self.own("new"), at: 40) })
        change("append", { $0.append(Self.entry(5_000)) }, { $0.append(Self.entry(5_000)) })
        change("append many", { $0 += (6_000..<6_400).map { Self.entry($0) } }, { $0 += (6_000..<6_400).map { Self.entry($0) } })
        let ids = Set([Self.entry(8).id, Self.entry(10).id, "first", "missing"])
        change("switch off", { $0.switchOff(ids) }, { for index in $0.indices where ids.contains($0[index].id) { $0[index].enabled = false } })
        change("remove by ID", { $0.removeRules(withIDs: ids) }, { $0.removeAll { ids.contains($0.id) } })
        change("remove by content", { $0.removeAll { $0.destination?.kind == .host } }, { $0.removeAll { $0.destination?.kind == .host } })
        change("own rules only", { $0 = $0.mapIndividual { $0.id == "last" ? nil : $0 } }, { $0.removeAll { $0.id == "last" } })
        change("pack", { $0.pack() }, { _ in })
        change("remove a group", { $0.removeRules(inGroup: "more") }, { $0.removeAll { $0.groupID == "more" } })
        change("all of another group", { $0 = RuleList($0, inGroup: "x") }, { $0 = $0.map { rule in with(rule) { $0.groupID = "x" } } })
        change("nothing left", { $0.removeAll() }, { $0.removeAll() })
    }
    /// The change lies between the ends that are said to be the same, and begins and ends where they end.
    private func expectChangesFound(_ old: RuleList, _ new: RuleList, _ comment: Comment) {
        let (start, oldEnd, end) = new.changes(from: old)
        let (before, after) = (Array(old), Array(new))
        #expect(Array(before[..<start]) == Array(after[..<start]) && Array(before[oldEnd...]) == Array(after[end...]), comment)
        #expect(start == Swift.min(oldEnd, end) || before[start] != after[start] && before[oldEnd - 1] != after[end - 1], comment)
    }
    private func with(_ rule: Rule, _ change: (inout Rule) -> Void) -> Rule {
        var rule = rule
        change(&rule)
        return rule
    }

    @Test("the IDs one list lacks are found, also when both share their packed entries")
    func missingIDsAreFound() {
        let list = RuleList(Self.rules)
        #expect(list.ids(missingIn: list).isEmpty)
        var fewer = list
        fewer.remove(at: 2)
        fewer.removeRules(inGroup: "more")
        let there = Set(fewer.map(\.id))
        #expect(list.ids(missingIn: fewer) == list.map(\.id).filter { !there.contains($0) })
        #expect(fewer.ids(missingIn: list).isEmpty)
        #expect(RuleList(Self.rules).ids(missingIn: fewer) == list.ids(missingIn: fewer))
        // A packed entry that was edited into a rule of its own is still there.
        var edited = list
        edited[3].notes = "why"
        #expect(list.ids(missingIn: edited).isEmpty && edited.ids(missingIn: list).isEmpty)
    }

    @Test("two rules with one ID are found wherever they stand")
    func repeatedIDsAreFound() {
        #expect(!RuleList(Self.rules).hasRepeatedIDs)
        for repeated in [Self.entry(7), Self.entry(97 * 5), Self.own("first"), Self.entry(1_033, "more")] {
            #expect(RuleList(Self.rules + [repeated]).hasRepeatedIDs, "\(repeated.id)")
        }
        #expect(RuleList(Self.rules + (0..<300).map { Self.entry($0) }).hasRepeatedIDs)
    }

    @Test("a list that grows by single entries stays packed")
    func aGrowingListStaysPacked() {
        var list = RuleList((0..<300).map { Self.entry($0) })
        for number in 300..<1_000 {
            list.append(Self.entry(number))
            list.pack()
        }
        #expect(list.packedRuns.count == 1 && list.individual.count < RuleList.packedFrom)
        #expect(Array(list) == (0..<1_000).map { Self.entry($0) })
    }

    @Test("a rule that says more than an entry, or says it in another way, stays a rule")
    func onlyPlainEntriesArePacked() {
        let odd: [(String, (inout Rule) -> Void)] = [
            ("notes", { $0.notes = "why" }), ("another action", { $0.action = .ask }), ("a priority", { $0.priority = 1 }),
            ("no priority", { $0.priority = nil }),
            ("no group", { $0.groupID = nil }), ("capitals", { $0.destination = Destination(.domain, "A.example") }),
            ("a last dot", { $0.destination = Destination(.domain, "a.example.") }), ("a range", { $0.destination = Destination(.ip, "10.0.0.1-10.0.0.9") }),
            ("no address", { $0.destination = Destination(.cidr, "10.0.0.0/33") }), ("a space in the ID", { $0.id = "a b" }),
            ("a long ID", { $0.id = String(repeating: "i", count: 257) }), ("several names", { $0.destination?.values = ["a.example"] })
        ]
        for (what, change) in odd {
            let rules = (0..<600).map { number in number == 300 ? with(Self.entry(3), change) : Self.entry(number + 10) }
            let list = RuleList(rules)
            #expect(list.packedRuns.map(\.entries.count) == [300, 299], "\(what)")
            #expect(list.individual.count == 1 && Array(list) == rules, "\(what)")
        }
    }

    // MARK: written down

    private static func encoder(compact: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.userInfo[RuleList.compactForm] = compact
        return encoder
    }

    @Test("without being asked for anything else a list is written as the array it always was")
    func theUsualFormIsTheArray() throws {
        let data = try Self.encoder().encode(RuleList(Self.rules))
        #expect(try data == Self.encoder().encode(Self.rules))
        #expect(try JSONDecoder().decode(RuleList.self, from: data) == RuleList(Self.rules))
    }

    @Test("the compact form is much smaller and reads back as the same rules")
    func theCompactFormReadsBack() throws {
        let list = RuleList(Self.rules)
        let data = try Self.encoder(compact: true).encode(list)
        #expect(data.count * 3 < (try Self.encoder().encode(list).count))
        let read = try JSONDecoder().decode(RuleList.self, from: data)
        #expect(Array(read) == Self.rules)
        #expect(read.packedRuns.count == 2)
    }

    @Test("a word is as short as it can be")
    func theWordsOfTheCompactForm() throws {
        func words(_ change: (inout Rule) -> Void) throws -> String {
            let rules = (0..<256).map { number in
                var rule = Self.entry(3)
                rule.enabled = nil
                rule.destination = Destination(.domain, "n\(number).example")
                rule.id = RuleIdentity.listEntry(groupID: "ads", kind: .domain, value: "n\(number).example")
                if number == 0 { change(&rule) }
                return rule
            }
            return String(try #require(RuleList(rules).packedRuns.first).entries.words(in: 0..<1))
        }
        #expect(try words { _ in } == "n0.example")
        #expect(try words { $0.enabled = false } == "-dn0.example")
        #expect(try words { $0.id = "mine" } == "=dn0.example,mine")
        #expect(
            try words {
                $0.destination = Destination(.cidr, "10.0.0.0/8")
                $0.enabled = true
            } == "+c10.0.0.0/8," + RuleIdentity.listEntry(groupID: "ads", kind: .domain, value: "n0.example"))
    }

    @Test(
        "entries that are none are refused, not left out",
        arguments: [
            "UPPER.example", "a..example", "=xa.example", "=", "=d", "=da.example,", "=i10.0.0.256", "=c10.0.0.0/64", "=c10.0.0.0", "a.example,id",
            "=da.example,\u{e9}",
            "a\tb"
        ])
    func invalidEntriesAreRefused(words: String) throws {
        let parts: [String: Any] = ["parts": [["group": "ads", "entries": "good.example " + words]]]
        let data = try JSONSerialization.data(withJSONObject: parts)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(RuleList.self, from: data) }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(RuleList.self, from: Data(#"{"parts":[{"entries":"a.example"}]}"#.utf8)) }
    }

    @Test("a stored list has the same bytes packed or not")
    func theStoredBytesAreTheSame() throws {
        let list = RuleList((0..<700).map { Self.entry($0) })
        let whole = RuleList(segments: [.rules(Array(list))])
        try #require(list.packedRuns.count == 1 && whole.packedRuns.isEmpty)
        let data = try BlocklistFile.encode(list)
        #expect(try BlocklistFile.encode(whole) == data)
        #expect(try BlocklistFile.decode(data, groupID: "ads") == list)
    }
}
