import FileSystemPort
import Foundation
import Security

/// Asks the system for administrator authority before a restore, as the product we study does. The real one shows the
/// system's own password sheet; tests answer directly.
public protocol AdminAuthorizing: Sendable {
    func authorize(reason: String) async -> Bool
}
/// Uses Authorization Services with the administrator right. The prompt text is ours.
public struct SystemAdminAuthorizer: AdminAuthorizing {
    public init() {}
    public func authorize(reason: String) async -> Bool {
        await Task.detached { () -> Bool in
            var ref: AuthorizationRef?
            guard AuthorizationCreate(nil, nil, [], &ref) == errAuthorizationSuccess, let ref else { return false }
            defer { AuthorizationFree(ref, [.destroyRights]) }
            return kAuthorizationRightExecute.withCString { rightName in
                kAuthorizationEnvironmentPrompt.withCString { promptName in
                    reason.withCString { text -> Bool in
                        var item = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
                        return withUnsafeMutablePointer(to: &item) { itemPointer -> Bool in
                            var rights = AuthorizationRights(count: 1, items: itemPointer)
                            var promptItem = AuthorizationItem(
                                name: promptName, valueLength: strlen(text), value: UnsafeMutableRawPointer(mutating: text), flags: 0)
                            return withUnsafeMutablePointer(to: &promptItem) { promptPointer -> Bool in
                                var environment = AuthorizationEnvironment(count: 1, items: promptPointer)
                                return AuthorizationCopyRights(ref, &rights, &environment, [.interactionAllowed, .extendRights, .preAuthorize], nil)
                                    == errAuthorizationSuccess
                            }
                        }
                    }
                }
            }
        }.value
    }
}

/// Keeps a copy of the current configuration before a restore replaces it: the newest eight, or fewer when long lists make them large.
public protocol BackupVaulting: Sendable {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL
    func copies() -> [URL]
}
public struct DirectoryBackupVault: BackupVaulting {
    public let directory: URL
    public let keep: Int
    /// The newest two copies are kept whatever they take, older ones only as long as all together stay below this. One copy of 150,000 names
    /// is 60 MB.
    let mostBytes: Int
    private static let endings = [".lsbackup", ".app-state.json"]
    private let fileSystem: any FileSystem
    public init(directory: URL, keep: Int = 8, mostBytes: Int = 150_000_000, fileSystem: any FileSystem = LiveFileSystem()) {
        self.directory = directory
        self.keep = keep
        self.mostBytes = mostBytes
        self.fileSystem = fileSystem
    }
    private static func stamp(_ now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        return f.string(from: now)
    }
    public func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL {
        try fileSystem.createDirectory(directory, mode: 0o700)
        var base = "before-restore-" + Self.stamp(now)
        var n = 1
        while fileSystem.exists(directory.appendingPathComponent(base + ".lsbackup")) {
            n += 1
            base = "before-restore-" + Self.stamp(now) + "-\(n)"
        }
        let main = directory.appendingPathComponent(base + ".lsbackup")
        try fileSystem.replace(main, with: lsbackup, mode: 0o600, durable: false)
        let state = directory.appendingPathComponent(base + ".app-state.json")
        try fileSystem.replace(state, with: appState, mode: 0o600, durable: false)
        removeOldCopies(justMade: Self.name(of: main))
        return main
    }
    /// A copy's two files share the name before their ending.
    private static func name(of url: URL) -> String {
        endings.reduce(url.lastPathComponent) { $0.hasSuffix($1) ? String($0.dropLast($1.count)) : $0 }
    }
    /// Newest first by when the file was written. The names say the local time, which goes back in autumn and on a flight west.
    private func newestFirst(_ names: [String]) -> [String] {
        let made = Dictionary(
            uniqueKeysWithValues: names.map { ($0, (try? fileSystem.attributes(directory.appendingPathComponent($0 + ".lsbackup")).modified) ?? .distantPast) })
        return names.sorted { made[$0] != made[$1] ? made[$0]! > made[$1]! : $0 > $1 }
    }
    private func removeOldCopies(justMade: String) {
        let pairs = Dictionary(grouping: kept(), by: Self.name(of:))
        // Whatever the clock says, the copy that was just made stays.
        let order = [justMade] + newestFirst(pairs.keys.filter { $0 != justMade })
        var bytes = 0
        for (index, name) in order.enumerated() {
            let pair = pairs[name] ?? []
            bytes += pair.reduce(0) { $0 + Int((try? fileSystem.attributes($1).size) ?? 0) }
            guard index >= keep || (index >= 2 && bytes > mostBytes) else { continue }
            for url in pair { try? fileSystem.remove(url) }
        }
    }
    private func kept() -> [URL] {
        ((try? fileSystem.list(directory)) ?? []).filter { url in
            url.lastPathComponent.hasPrefix("before-restore-") && Self.endings.contains { url.lastPathComponent.hasSuffix($0) }
        }
    }
    public func copies() -> [URL] {
        let files = kept().filter { $0.lastPathComponent.hasSuffix(".lsbackup") }
        let byName = Dictionary(uniqueKeysWithValues: files.map { (Self.name(of: $0), $0) })
        return newestFirst(Array(byName.keys)).compactMap { byName[$0] }
    }
}
