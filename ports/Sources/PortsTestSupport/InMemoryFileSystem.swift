import FileSystemPort
import Foundation

/// A file system in memory that can be told to fail. Stores built on `FileSystem` use it to test the paths a real disk
/// rarely takes: a write that fails half way, a rename that is refused, a directory that cannot be listed.
public final class InMemoryFileSystem: FileSystem, @unchecked Sendable {
    public enum Operation: Sendable, Equatable { case read, attributes, list, createDirectory, replace, copy, move, swap, remove, setMode }

    /// One completed `replace`, as the store asked for it (its mode and whether it asked for a sync).
    public struct Replacement: Equatable, Sendable {
        public var url: URL
        public var mode: UInt16
        public var durable: Bool
    }

    private struct Node {
        var kind: FileKind
        var data: Data
        var mode: UInt16
        var ownerID: UInt32
        var groupID: UInt32
        var modified: Date
    }

    private let lock = NSLock()
    private var nodes: [String: Node] = ["/": Node(kind: .directory, data: Data(), mode: 0o755, ownerID: 0, groupID: 0, modified: .distantPast)]
    private var faults: [(operation: Operation, path: String?, error: FileSystemError)] = []
    private var replaceTears = false
    private var replaced: [Replacement] = []
    public var ownerID: UInt32
    public var swapSupported = true
    /// The time stamped on files as they change.
    public var now: @Sendable () -> Date

    public init(ownerID: UInt32 = 501, now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }) {
        self.ownerID = ownerID
        self.now = now
    }

    // MARK: Test controls

    /// The next `operation` (on `url`, or on any path when nil) throws `error` instead of acting. Faults fire once, in order.
    public func failNext(_ operation: Operation, at url: URL? = nil, with error: FileSystemError = .io("injected fault", code: 5)) {
        lock.withLock { faults.append((operation, url.map(Self.key), error)) }
    }

    /// Makes the next `replace` leave the target untouched and throw, as a crash before the rename would.
    public func tearNextReplace() { lock.withLock { replaceTears = true } }

    /// Puts a file in place directly, with the given attributes, for tests of what a store finds on disk.
    public func seed(_ url: URL, _ data: Data, mode: UInt16 = 0o600, ownerID: UInt32? = nil, groupID: UInt32 = 20, kind: FileKind = .regular) {
        lock.withLock {
            ensureParents(Self.key(url))
            nodes[Self.key(url)] = Node(kind: kind, data: data, mode: mode, ownerID: ownerID ?? self.ownerID, groupID: groupID, modified: now())
        }
    }

    /// Every `replace` that went through, in order, so a test can check how a store wrote (mode, `durable`).
    public var replacements: [Replacement] { lock.withLock { replaced } }

    /// Every path in the file system, sorted.
    public var paths: [String] { lock.withLock { nodes.keys.sorted() } }

    // MARK: FileSystem

    public func read(_ url: URL) throws(FileSystemError) -> Data {
        try locked { () throws(FileSystemError) in
            try fault(.read, url)
            guard let node = nodes[Self.key(url)] else { throw .notFound(url.path) }
            guard node.kind == .regular else { throw .io("is a directory: \(url.path)", code: 21) }
            return node.data
        }
    }

    public func exists(_ url: URL) -> Bool { lock.withLock { nodes[Self.key(url)] != nil } }

    public func attributes(_ url: URL) throws(FileSystemError) -> FileAttributes {
        try locked { () throws(FileSystemError) in
            try fault(.attributes, url)
            guard let node = nodes[Self.key(url)] else { throw .notFound(url.path) }
            return FileAttributes(
                kind: node.kind, size: Int64(node.data.count), mode: node.mode, ownerID: node.ownerID, groupID: node.groupID, modified: node.modified)
        }
    }

    public func list(_ directory: URL) throws(FileSystemError) -> [URL] {
        try locked { () throws(FileSystemError) in
            try fault(.list, directory)
            let key = Self.key(directory)
            guard let node = nodes[key] else { throw .notFound(directory.path) }
            guard node.kind == .directory else { throw .io("not a directory: \(directory.path)", code: 20) }
            return children(of: key).map { URL(fileURLWithPath: $0) }
        }
    }

    public func createDirectory(_ url: URL, mode: UInt16) throws(FileSystemError) {
        try locked { () throws(FileSystemError) in
            try fault(.createDirectory, url)
            let key = Self.key(url)
            if let node = nodes[key] {
                guard node.kind == .directory else { throw .io("not a directory: \(url.path)", code: 20) }
                return
            }
            ensureParents(key, mode: mode)
            nodes[key] = Node(kind: .directory, data: Data(), mode: mode, ownerID: ownerID, groupID: 20, modified: now())
        }
    }

    public func replace(_ url: URL, with data: Data, mode: UInt16, durable: Bool) throws(FileSystemError) {
        try locked { () throws(FileSystemError) in
            try fault(.replace, url)
            if replaceTears {
                replaceTears = false
                throw .io("torn replace of \(url.path)", code: 5)
            }
            let key = Self.key(url)
            guard let parent = nodes[Self.parent(of: key)], parent.kind == .directory else { throw .notFound(url.deletingLastPathComponent().path) }
            nodes[key] = Node(kind: .regular, data: data, mode: mode, ownerID: ownerID, groupID: 20, modified: now())
            replaced.append(Replacement(url: url, mode: mode, durable: durable))
        }
    }

    public func copy(_ source: URL, to destination: URL) throws(FileSystemError) {
        try locked { () throws(FileSystemError) in
            try fault(.copy, source)
            let from = Self.key(source)
            let to = Self.key(destination)
            guard nodes[from] != nil else { throw .notFound(source.path) }
            guard nodes[to] == nil else { throw .io("already exists: \(destination.path)", code: 17) }
            guard let parent = nodes[Self.parent(of: to)], parent.kind == .directory else { throw .notFound(Self.parent(of: to)) }
            for (path, node) in subtree(from) { nodes[to + path.dropFirst(from.count)] = node }
        }
    }

    public func move(_ source: URL, to destination: URL) throws(FileSystemError) {
        try locked { () throws(FileSystemError) in
            try fault(.move, source)
            try rename(Self.key(source), Self.key(destination))
        }
    }

    public func swap(_ first: URL, _ second: URL) throws(FileSystemError) {
        try locked { () throws(FileSystemError) in
            try fault(.swap, first)
            guard swapSupported else { throw .unsupported("atomic swap on the volume of \(first.path)") }
            let a = Self.key(first)
            let b = Self.key(second)
            guard nodes[a] != nil else { throw .notFound(first.path) }
            guard nodes[b] != nil else { throw .notFound(second.path) }
            let subtreeA = subtree(a)
            let subtreeB = subtree(b)
            for (path, _) in subtreeA { nodes[path] = nil }
            for (path, _) in subtreeB { nodes[path] = nil }
            for (path, node) in subtreeA { nodes[b + path.dropFirst(a.count)] = node }
            for (path, node) in subtreeB { nodes[a + path.dropFirst(b.count)] = node }
        }
    }

    public func moveAside(_ url: URL, suffix: String) throws(FileSystemError) -> URL? {
        try locked { () throws(FileSystemError) -> URL? in
            let key = Self.key(url)
            guard nodes[key] != nil else { return nil }
            try fault(.move, url)
            var candidate = "\(key).\(suffix)"
            var attempt = 1
            while nodes[candidate] != nil {
                attempt += 1
                candidate = "\(key).\(suffix)-\(attempt)"
            }
            try rename(key, candidate)
            return URL(fileURLWithPath: candidate)
        }
    }

    public func remove(_ url: URL) throws(FileSystemError) {
        try locked { () throws(FileSystemError) in
            try fault(.remove, url)
            for (path, _) in subtree(Self.key(url)) { nodes[path] = nil }
        }
    }

    public func setMode(_ url: URL, mode: UInt16) throws(FileSystemError) {
        try locked { () throws(FileSystemError) in
            try fault(.setMode, url)
            guard nodes[Self.key(url)] != nil else { throw .notFound(url.path) }
            nodes[Self.key(url)]?.mode = mode
        }
    }

    // MARK: Helpers (call with the lock held)

    private func locked<T>(_ body: () throws(FileSystemError) -> T) throws(FileSystemError) -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func fault(_ operation: Operation, _ url: URL) throws(FileSystemError) {
        let key = Self.key(url)
        guard let index = faults.firstIndex(where: { $0.operation == operation && ($0.path == nil || $0.path == key) }) else { return }
        throw faults.remove(at: index).error
    }

    private func rename(_ source: String, _ destination: String) throws(FileSystemError) {
        guard nodes[source] != nil else { throw .notFound(source) }
        guard let parent = nodes[Self.parent(of: destination)], parent.kind == .directory else { throw .notFound(Self.parent(of: destination)) }
        let moving = subtree(source)
        for (path, _) in subtree(destination) { nodes[path] = nil }
        for (path, _) in moving { nodes[path] = nil }
        for (path, node) in moving { nodes[destination + path.dropFirst(source.count)] = node }
    }

    private func subtree(_ key: String) -> [(String, Node)] {
        nodes.filter { $0.key == key || $0.key.hasPrefix(key == "/" ? "/" : key + "/") }.map { ($0.key, $0.value) }
    }

    private func children(of key: String) -> [String] {
        nodes.keys.filter { $0 != key && Self.parent(of: $0) == key }.sorted()
    }

    private func ensureParents(_ key: String, mode: UInt16 = 0o755) {
        var parent = Self.parent(of: key)
        var missing: [String] = []
        while nodes[parent] == nil {
            missing.append(parent)
            parent = Self.parent(of: parent)
        }
        for path in missing.reversed() {
            nodes[path] = Node(kind: .directory, data: Data(), mode: mode, ownerID: ownerID, groupID: 20, modified: now())
        }
    }

    private static func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private static func parent(of key: String) -> String {
        guard let slash = key.lastIndex(of: "/"), slash != key.startIndex else { return "/" }
        return String(key[..<slash])
    }
}
