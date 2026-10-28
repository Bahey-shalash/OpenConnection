import Foundation
import Darwin

/// File operations the installer needs. Injectable so tests can fail any step.
public protocol InstallFileOps {
    func copy(_ from: URL, to: URL) throws
    /// Atomically exchanges two directories. Throws `ENOTSUP`-style error when unsupported.
    func swap(_ a: URL, _ b: URL) throws
    func move(_ from: URL, to: URL) throws
    func remove(_ url: URL) throws
}

public struct DefaultInstallFileOps: InstallFileOps {
    public init() {}
    public func copy(_ from: URL, to: URL) throws { try FileManager.default.copyItem(at: from, to: to) }
    public func move(_ from: URL, to: URL) throws { try FileManager.default.moveItem(at: from, to: to) }
    public func remove(_ url: URL) throws { try FileManager.default.removeItem(at: url) }
    public func swap(_ a: URL, _ b: URL) throws {
        if renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}

public struct InstallReceipt: Equatable, Sendable {
    public let installed: BundleInfo
    public let previous: BundleInfo
    public let backup: URL
}

/// Replaces the installed app with a new bundle: stage next to the target, swap atomically, run the
/// post-install check, keep the previous version in `backupDirectory`, and roll back on any failure.
public struct AtomicInstaller {
    public let backupDirectory: URL
    public let ops: InstallFileOps
    /// How many previous versions to keep (1 means only the one before the current).
    public let keep: Int

    public init(backupDirectory: URL, ops: InstallFileOps = DefaultInstallFileOps(), keep: Int = 1) {
        self.backupDirectory = backupDirectory
        self.ops = ops
        self.keep = max(1, keep)
    }

    func backupURL(for info: BundleInfo, name: String) -> URL {
        backupDirectory.appendingPathComponent("\(name)-\(info.version)-\(info.build)")
            .appendingPathExtension("app")
    }

    /// - Parameter postInstallCheck: runs on the installed bundle; throwing triggers rollback.
    public func install(new: URL, over target: URL, postInstallCheck: (URL) throws -> Void = { _ in }) throws -> InstallReceipt {
        let fm = FileManager.default
        let previous = try BundleInfo.read(from: target)
        let incoming = try BundleInfo.read(from: new)
        try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let name = target.deletingPathExtension().lastPathComponent
        let sibling = target.deletingLastPathComponent().appendingPathComponent(".\(name).oc-new-\(UUID().uuidString.prefix(8))")
        let backup = backupURL(for: previous, name: name)

        // 1. Copy onto the target's volume so the swap is a same-volume rename.
        do { try ops.copy(new, to: sibling) } catch {
            try? ops.remove(sibling)
            throw UpdateError.installFailed("copy: \(error)")
        }
        // 2. Exchange. After this the old bundle sits at `sibling`.
        var swapped = false
        do {
            try ops.swap(sibling, target)
            swapped = true
        } catch {
            do {
                // Fallback for volumes without RENAME_SWAP: two renames, undone if the second fails.
                try ops.move(target, to: backup)
                do { try ops.move(sibling, to: target) } catch {
                    try ops.move(backup, to: target)
                    try? ops.remove(sibling)
                    throw UpdateError.rolledBack("rename: \(error)")
                }
                try finish(previous: previous, incoming: incoming, target: target, backup: backup, name: name, check: postInstallCheck, oldLocation: nil)
                return InstallReceipt(installed: incoming, previous: previous, backup: backup)
            } catch let e as UpdateError { throw e } catch {
                try? ops.remove(sibling)
                throw UpdateError.installFailed("\(error)")
            }
        }
        assert(swapped)
        try finish(previous: previous, incoming: incoming, target: target, backup: backup, name: name, check: postInstallCheck, oldLocation: sibling)
        return InstallReceipt(installed: incoming, previous: previous, backup: backup)
    }

    /// Post-install check, then retire the old copy into the backup folder. Rolls back on failure.
    private func finish(
        previous: BundleInfo, incoming: BundleInfo, target: URL, backup: URL, name: String,
        check: (URL) throws -> Void, oldLocation: URL?
    ) throws {
        do {
            let now = try BundleInfo.read(from: target)
            guard now == incoming else { throw UpdateError.bundleMismatch("installed bundle differs from the verified one") }
            try check(target)
            if let old = oldLocation {
                try? ops.remove(backup)
                try ops.move(old, to: backup)
            }
        } catch {
            // Roll back: put the previous bundle back at the target.
            if let old = oldLocation {
                do {
                    try ops.swap(old, target)
                    try? ops.remove(old)
                } catch { throw UpdateError.installFailed("rollback swap failed: \(error); previous version is at \(old.path)") }
            } else {
                let failed = target.deletingLastPathComponent().appendingPathComponent(".\(name).oc-failed")
                do {
                    try ops.move(target, to: failed)
                    try ops.move(backup, to: target)
                    try? ops.remove(failed)
                } catch { throw UpdateError.installFailed("rollback failed: \(error); previous version is at \(backup.path)") }
            }
            throw UpdateError.rolledBack("\(error)")
        }
        prune(name: name, current: backup)
    }

    private func prune(name: String, current: URL) {
        let fm = FileManager.default
        guard let all = try? fm.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let mine = all.filter { $0.lastPathComponent.hasPrefix(name + "-") && $0.pathExtension == "app" }
        let sorted = mine.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for old in sorted.dropFirst(keep) where old != current { try? ops.remove(old) }
    }

    /// Restores the kept previous version over `target` (the user-triggered "go back").
    /// - Parameter admit: runs on the backup bundle before anything is swapped; throwing refuses the restore and puts the
    ///   backup back. Required, because the backup folder is user-writable and needs the same admission as an update.
    public func restorePrevious(
        over target: URL, admit: (URL) throws -> Void,
        postInstallCheck: (URL) throws -> Void = { _ in }
    ) throws -> InstallReceipt {
        let name = target.deletingPathExtension().lastPathComponent
        let all = (try? FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: nil)) ?? []
        let candidates = all.filter { $0.lastPathComponent.hasPrefix(name + "-") && $0.pathExtension == "app" }
        guard let latest = candidates.max(by: { ((try? BundleInfo.read(from: $0).build) ?? 0) < ((try? BundleInfo.read(from: $1).build) ?? 0) })
        else { throw UpdateError.noPreviousVersion }
        // Reuse the normal path: the bad current version becomes the new backup.
        let staging = backupDirectory.appendingPathComponent(".restore-\(UUID().uuidString.prefix(8)).app")
        try ops.move(latest, to: staging)
        let receipt: InstallReceipt
        do {
            try admit(staging)
            receipt = try install(new: staging, over: target, postInstallCheck: postInstallCheck)
        } catch {
            do { try ops.move(staging, to: latest) } catch let moveError {
                // The staging folder is now the only copy of the previous version: keep it and say where it is.
                throw UpdateError.installFailed("\(error); the previous version could not be put back (\(moveError)) and is kept at \(staging.path)")
            }
            throw error
        }
        try? ops.remove(staging)
        return receipt
    }
}
