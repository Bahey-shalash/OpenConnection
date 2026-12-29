import Foundation

/// A policy file with all its lists, read and checked as one: with a list that cannot be read, or holds no name, there is no folder at all, so
/// nothing ever works with a part of it.
public struct PolicyFolder: Sendable {
    /// Where the lists that a change replaces are written, beside the policy file: opening that file goes back.
    public static let previousPath = "previous/policy.json"

    public let file: PolicyFile
    public let lists: [PolicyFileList]

    /// - Parameter list: the bytes of a list, by the path the policy file gives (its parts are checked, and it is below the file's folder).
    public init(_ data: Data, isPublicSuffix: (String) -> Bool = { _ in false }, list: (String) throws -> Data) throws {
        file = try PolicyFile(parsing: data)
        lists = try file.lists.map { try PolicyFileList($0, data: try list($0.path), isPublicSuffix: isPublicSuffix) }
    }
    /// What a file that was just written says, without reading it back.
    public init(_ export: PolicyFile.Export) throws {
        file = export.file
        lists = try file.lists.map { try PolicyFileList($0, data: PolicyFileList.text(export.names[$0.path] ?? [])) }
    }

    public func plan(for current: Configuration) throws -> PolicyFilePlan { try PolicyFilePlan(file, lists: lists, current: current) }
}

extension PolicyFile.Export {
    /// The files to write, in this order: the lists, then the policy file as `path`, so a policy file is never there without its lists.
    public func files(as path: String) -> [(path: String, data: Data)] {
        let beside = (path as NSString).deletingLastPathComponent
        let lists = file.lists.map { ((beside as NSString).appendingPathComponent($0.path), PolicyFileList.text(names[$0.path] ?? [])) }
        return lists + [(path, file.serialized())]
    }
}

extension PolicyFilePlan {
    /// Those of `hosts` that nothing blocks now and this change would block, in their order, while `profile` is active.
    public func newlyBlocked(among hosts: [String], in current: Configuration, profile: String?, now: Date) throws -> [String] {
        let before = DNSBlockMatcher(engine: try PolicyEngine(policy: current.policy(forProfile: profile)))
        let after = DNSBlockMatcher(engine: try PolicyEngine(policy: applied(to: current).policy(forProfile: profile)))
        func isBlocked(_ host: String, by matcher: DNSBlockMatcher) -> Bool { matcher.decision(name: host, process: nil, now: now) != nil }
        return hosts.filter { isBlocked($0, by: after) && !isBlocked($0, by: before) }
    }
}
