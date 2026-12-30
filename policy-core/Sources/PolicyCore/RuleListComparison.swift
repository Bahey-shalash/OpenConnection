import Foundation

extension RuleList {
    /// Where the list differs from an older one: the rules before `start` are the same in both, and so are those behind `end` here and behind
    /// `oldEnd` there. Packed entries are compared as they are, so a change of one rule beside a long list is found without making its rules.
    public func changes(from old: RuleList) -> (start: Int, oldEnd: Int, end: Int) {
        let shorter = Swift.min(count, old.count)
        var start = 0
        while start < shorter {
            let (a, b) = (rest(from: start), old.rest(from: start))
            let length = Swift.min(a.range.count, b.range.count)
            let same = Self.same(a, b, length)
            start += same
            if same < length { break }
        }
        var tail = 0
        while tail < shorter - start {
            let (a, b) = (rest(before: count - tail), old.rest(before: old.count - tail))
            let length = Swift.min(a.range.count, b.range.count, shorter - start - tail)
            let same = Self.sameAtEnd(a, b, length)
            tail += same
            if same < length { break }
        }
        return (start, old.count - tail, count - tail)
    }

    private typealias Part = (segment: Segment, range: Range<Int>)
    private func rest(from position: Int) -> Part {
        let place = place(of: position)
        return (segments[place.segment], place.offset..<segments[place.segment].count)
    }
    private func rest(before position: Int) -> Part {
        let place = place(of: position - 1)
        return (segments[place.segment], 0..<place.offset + 1)
    }
    /// How many of the first `length` rules are the same.
    private static func same(_ a: Part, _ b: Part, _ length: Int) -> Int {
        if whole(a, b, length) { return length }
        return (0..<length).first { !same(a.segment, a.range.lowerBound + $0, b.segment, b.range.lowerBound + $0) } ?? length
    }
    private static func sameAtEnd(_ a: Part, _ b: Part, _ length: Int) -> Int {
        if whole(a, b, length) { return length }
        return (0..<length).first { !same(a.segment, a.range.upperBound - 1 - $0, b.segment, b.range.upperBound - 1 - $0) } ?? length
    }
    /// Whether both are the same part of one packed list, which is the usual case.
    private static func whole(_ a: Part, _ b: Part, _ length: Int) -> Bool {
        if case .entries(let entries) = a.segment, case .entries(let others) = b.segment { entries === others && a.range == b.range } else { false }
    }
    private static func same(_ a: Segment, _ index: Int, _ b: Segment, _ other: Int) -> Bool {
        switch (a, b) {
        case (.rules(let a), .rules(let b)): a[index] == b[other]
        case (.entries(let a), .entries(let b)): ListEntries.same(a, index, b, other)
        case (.rules(let a), .entries(let b)): a[index] == b.rule(at: other)
        case (.entries(let a), .rules(let b)): a.rule(at: index) == b[other]
        }
    }
}
