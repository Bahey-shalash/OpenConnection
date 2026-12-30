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

/// Keeps a copy of the current configuration before a restore replaces it, newest eight.
public protocol BackupVaulting: Sendable {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL
    func copies() -> [URL]
}
public struct DirectoryBackupVault: BackupVaulting {
    public let directory: URL
    public let keep: Int
    private let fileSystem: any FileSystem
    public init(directory: URL, keep: Int = 8, fileSystem: any FileSystem = LiveFileSystem()) {
        self.directory = directory
        self.keep = keep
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
        for suffix in [".lsbackup", ".app-state.json"] {
            let old = copiesWithSuffix(suffix)
            for url in old.dropFirst(keep) { try? fileSystem.remove(url) }
        }
        return main
    }
    private func copiesWithSuffix(_ suffix: String) -> [URL] {
        let all = (try? fileSystem.list(directory)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix("before-restore-") && $0.lastPathComponent.hasSuffix(suffix) }.sorted {
            $0.lastPathComponent > $1.lastPathComponent
        }
    }
    public func copies() -> [URL] { copiesWithSuffix(".lsbackup") }
}
