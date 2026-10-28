import Foundation

/// Dotted numeric version with an optional pre-release label ("1.4.0-beta.2").
/// A release sorts above any pre-release of the same numbers.
public struct Version: Comparable, Hashable, Codable, CustomStringConvertible, Sendable {
    public let numbers: [Int]
    public let prerelease: String?

    public init?(_ text: String) {
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let head = parts.first, !head.isEmpty else { return nil }
        var nums: [Int] = []
        for piece in head.split(separator: ".", omittingEmptySubsequences: false) {
            guard let n = Int(piece), n >= 0 else { return nil }
            nums.append(n)
        }
        guard !nums.isEmpty else { return nil }
        while nums.count > 1, nums.last == 0 { nums.removeLast() }
        numbers = nums
        if parts.count == 2 {
            guard !parts[1].isEmpty else { return nil }
            prerelease = String(parts[1])
        } else {
            prerelease = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let v = Version(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad version \(text)"))
        }
        self = v
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }

    public var description: String {
        numbers.map(String.init).joined(separator: ".") + (prerelease.map { "-" + $0 } ?? "")
    }
    public var isPrerelease: Bool { prerelease != nil }

    public static func < (a: Version, b: Version) -> Bool {
        let n = max(a.numbers.count, b.numbers.count)
        for i in 0..<n {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        switch (a.prerelease, b.prerelease) {
        case (nil, nil): return false
        case (nil, _): return false
        case (_, nil): return true
        case (let p?, let q?): return p.compare(q, options: .numeric) == .orderedAscending
        }
    }
}
