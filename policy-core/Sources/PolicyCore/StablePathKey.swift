import Foundation

/// A key for a program's place that stays the same when a part of its path is new every time.
///
/// Three kinds of folders do that: the temporary folders, where macOS runs a freshly downloaded app from a random place; Homebrew, which
/// gives every version its own folder; and the Nix store, whose folders begin with a hash. The part that moves becomes `*`, so a rule
/// for `wget` still fits after an update. Any other path is its own key.
public enum StablePathKey {
    static let prefix = "path."

    private static let temporaryFolders = [["private", "tmp"], ["private", "var", "folders"]]
    private static let bundleExtensions: Set<String> = ["app", "framework", "bundle", "pkg", "wdgt", "xpc"]
    private static let homebrewFolders: Set<String> = ["brew", ".brew", "homebrew", ".homebrew"]
    private static let homebrewShelves = [["Cellar"], ["Caskroom"], ["Library", "Homebrew", "vendor"]]
    /// The letters Nix writes its hashes with: digits and lower case without e, o, t and u.
    private static let nixLetters = Set("0123456789abcdfghijklmnpqrsvwxyz")
    private static let nixHashLength = 32

    /// Whether two paths are the same, or lead to the same place in an app that macOS runs from a random folder. It does so with a downloaded
    /// app that was not moved, and takes another folder at every start.
    public static func isSameProgram(_ path: String, _ other: String) -> Bool {
        if path == other { return true }
        guard let place = placeInTranslocated(path) else { return false }
        return place == placeInTranslocated(other)
    }
    /// What follows `AppTranslocation/<UUID>/d/` in the path of such an app.
    private static func placeInTranslocated(_ path: String) -> Substring? {
        guard path.hasPrefix("/private/var/folders/"), let folder = path.range(of: "/AppTranslocation/") else { return nil }
        let parts = path[folder.upperBound...].split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count == 3 && UUID(uuidString: String(parts[0])) != nil && parts[1] == "d" ? parts[2] : nil
    }

    static func key(forPath path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // Nothing to name in a path that ends with a slash.
        guard let last = parts.last, !last.isEmpty else { return path }
        guard let stable = temporary(parts) ?? homebrew(parts) ?? nixStore(parts) else { return path }
        return prefix + stable.joined(separator: "/")
    }

    /// In a temporary folder the outermost bundle counts, with what is inside it; a program outside a bundle counts by its name.
    private static func temporary(_ parts: [String]) -> [String]? {
        guard let folder = temporaryFolders.first(where: { parts.starts(with: $0) }), parts.count > folder.count else { return nil }
        let inside = parts.dropFirst(folder.count)
        let bundle = inside.indices.first { index in
            isBundle(parts[index]) && index + 2 < parts.endIndex && parts[index + 1] == "Contents"
        }
        return folder + ["*"] + (bundle.map { Array(parts[$0...]) } ?? Array(inside.suffix(1)))
    }

    private static func isBundle(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return bundleExtensions.contains(String(name[name.index(after: dot)...]))
    }

    /// `<where Homebrew lives>/<shelf>/<package>/<version>/…`: the version goes.
    private static func homebrew(_ parts: [String]) -> [String]? {
        var index: Int
        switch parts.first {
        case "opt": index = 1
        case "usr" where parts.dropFirst().first == "local": index = 2
        case "Users" where parts.count > 2 && !parts[1].isEmpty: index = 2
        default: return nil
        }
        if index < parts.count, homebrewFolders.contains(parts[index]) { index += 1 }
        guard let shelf = homebrewShelves.first(where: { parts[index...].starts(with: $0) }) else { return nil }
        let version = index + shelf.count + 1
        guard version + 1 < parts.count, !parts[version - 1].isEmpty, !parts[version].isEmpty else { return nil }
        return parts[..<version] + ["*"] + parts[(version + 1)...]
    }

    /// `/nix/store/<hash>-<name>[-<version>]/…`: the hash and the version go. A version is what follows the first hyphen before a digit.
    private static func nixStore(_ parts: [String]) -> [String]? {
        guard parts.count > 3, parts.starts(with: ["nix", "store"]) else { return nil }
        let hash = parts[2].prefix(nixHashLength)
        let rest = parts[2].dropFirst(nixHashLength)
        guard hash.count == nixHashLength, hash.allSatisfy(nixLetters.contains), rest.first == "-", rest.count > 1 else { return nil }
        let words = rest.dropFirst().split(separator: "-", omittingEmptySubsequences: false)
        let version = words.indices.dropFirst(words[0].isEmpty ? 2 : 1).first { words[$0].first.map { ("0"..."9").contains($0) } ?? false }
        let name = words[..<(version ?? words.endIndex)].joined(separator: "-")
        return ["nix", "store", "*-" + name + (version == nil ? "" : "-*")] + parts[3...]
    }
}
