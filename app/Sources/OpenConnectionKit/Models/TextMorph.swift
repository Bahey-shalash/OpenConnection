/// How one word turns into another: which letters both share, so that they can stay and move, and which go or arrive. "Allow" keeps all its
/// letters in "Allowed"; "SPD" keeps S, P and D in "SPEED" while two E's appear between them.
struct TextMorph: Equatable, Sendable {
    /// A letter both words have, by its position in each.
    struct Kept: Equatable, Sendable {
        let from: Int
        let to: Int
    }
    let old: [Character]
    let new: [Character]
    let kept: [Kept]
    let leaving: [Int]
    let arriving: [Int]
    /// Longer texts are sentences. Their letters would swarm, so they only fade.
    static let longest = 48

    init(from old: String, to new: String) {
        self.old = Array(old)
        self.new = Array(new)
        let kept = Self.shared(self.old, self.new)
        self.kept = kept
        let stay = Set(kept.map(\.from))
        let came = Set(kept.map(\.to))
        leaving = self.old.indices.filter { !stay.contains($0) }
        arriving = self.new.indices.filter { !came.contains($0) }
    }

    /// The longest common run of letters in order. Words that share less than half of the shorter one have nothing worth keeping.
    private static func shared(_ a: [Character], _ b: [Character]) -> [Kept] {
        guard !a.isEmpty, !b.isEmpty, a.count <= longest, b.count <= longest else { return [] }
        var best = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in a.indices.reversed() {
            for j in b.indices.reversed() { best[i][j] = a[i] == b[j] ? best[i + 1][j + 1] + 1 : max(best[i + 1][j], best[i][j + 1]) }
        }
        guard best[0][0] * 2 >= min(a.count, b.count) else { return [] }
        var kept: [Kept] = []
        var (i, j) = (0, 0)
        while i < a.count, j < b.count {
            if a[i] == b[j], best[i][j] == best[i + 1][j + 1] + 1 {
                kept.append(Kept(from: i, to: j))
                i += 1
                j += 1
            } else if best[i + 1][j] >= best[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return kept
    }
}
