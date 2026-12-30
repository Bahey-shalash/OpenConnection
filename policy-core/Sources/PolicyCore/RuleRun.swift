import Foundation

/// Rules of one list that stand next to each other, and where they stand among all rules. A list is sent and stored in runs, because the
/// order of the rules decides which of two equal ones is credited.
public struct RuleRun: Codable, Sendable {
    /// The position of the first of them among all rules.
    public var start: Int
    public var rules: RuleList
    public init(start: Int, rules: RuleList) {
        self.start = start
        self.rules = rules
    }
}

extension RuleList {
    /// The rules of a group with their places: at most `limit` of them, after the first `skipped`.
    public func runs(inGroup id: String, skipping skipped: Int = 0, limit: Int = .max) -> [RuleRun] {
        var runs: [RuleRun] = []
        var (toSkip, left, position) = (skipped, limit, 0)
        func take(_ rules: Segment, at start: Int) {
            if let last = runs.last, last.start + last.rules.count == start {
                runs[runs.count - 1].rules.append(rules)
            } else {
                runs.append(RuleRun(start: start, rules: RuleList(segments: [rules])))
            }
        }
        for segment in segments {
            guard left > 0 else { break }
            switch segment {
            case .rules(let rules):
                for (offset, rule) in rules.enumerated() where rule.groupID == id && left > 0 {
                    if toSkip > 0 {
                        toSkip -= 1
                    } else {
                        take(.rules([rule]), at: position + offset)
                        left -= 1
                    }
                }
            case .entries(let entries) where entries.groupID == id:
                let first = Swift.min(toSkip, entries.count)
                let last = first + Swift.min(left, entries.count - first)
                toSkip -= first
                left -= last - first
                if let part = entries.keeping(first..<last) { take(.entries(part), at: position + first) }
            case .entries: break
            }
            position += segment.count
        }
        return runs
    }

    /// This list with the runs back in their places. Nil when they do not fit: two in one place, or one behind the end.
    public func weaving(_ runs: [RuleRun]) -> RuleList? {
        var whole = RuleList()
        var read = 0
        for run in runs.sorted(by: { $0.start < $1.start }) {
            let (gap, overflow) = run.start.subtractingReportingOverflow(whole.count)
            guard !overflow, gap >= 0, gap <= count - read else { return nil }
            whole.append(part(read..<read + gap))
            read += gap
            whole.append(joining: run.rules)
        }
        whole.append(part(read..<count))
        return whole
    }
    /// Appends a list. A packed run that goes on with the same group stays one table: a list that came in pages is asked as one.
    private mutating func append(joining list: RuleList) {
        guard case .entries(let last)? = segments.last, case .entries(let next)? = list.segments.first, let longer = last.followed(by: next) else {
            return append(list)
        }
        self = RuleList(segments: segments.dropLast() + [.entries(longer)] + list.segments.dropFirst())
    }
}
