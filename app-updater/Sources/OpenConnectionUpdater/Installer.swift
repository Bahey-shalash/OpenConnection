import FileSystemPort
import Foundation

public struct InstallReceipt: Equatable, Sendable {
    public let installed: BundleInfo
    public let previous: BundleInfo
    public let backup: URL
}

/// Replaces the installed app with a new bundle: stage next to the target, swap atomically, run the
/// post-install check, keep the previous version in `backupDirectory`, and roll back on any failure.
public struct AtomicInstaller {
    public let backupDirectory: URL
    public let fileSystem: any FileSystem
    /// How many previous versions to keep (1 means only the one before the current).
    public let keep: Int

    public init(backupDirectory: URL, fileSystem: any FileSystem, keep: Int = 1) {
        self.backupDirectory = backupDirectory
        self.fileSystem = fileSystem
        self.keep = max(1, keep)
    }

    func backupURL(for info: BundleInfo, name: String) -> URL {
        backupDirectory.appendingPathComponent("\(name)-\(info.version)-\(info.build)")
            .appendingPathExtension("app")
    }

    /// - Parameter admit: the admission decision (`BundleAdmission`). It runs on the copy staged next to the target before anything is swapped,
    ///   so unverified bytes never reach the app's path, and a refusal leaves the target untouched. It runs again on the installed bundle, and
    ///   throwing there triggers rollback.
    public func install(new: URL, over target: URL, admit: (URL) throws -> Void) throws -> InstallReceipt {
        let previous = try BundleInfo.read(from: target)
        let incoming = try BundleInfo.read(from: new)
        try fileSystem.createDirectory(backupDirectory, mode: 0o755)
        let name = target.deletingPathExtension().lastPathComponent
        let sibling = target.deletingLastPathComponent().appendingPathComponent(".\(name).oc-new-\(UUID().uuidString.prefix(8))")
        let backup = backupURL(for: previous, name: name)

        // 1. Copy onto the target's volume so the swap is a same-volume rename.
        do { try fileSystem.copy(new, to: sibling) } catch {
            try? fileSystem.remove(sibling)
            throw UpdateError.installFailed("copy: \(error)")
        }
        do { try admit(sibling) } catch {
            try? fileSystem.remove(sibling)
            throw error
        }
        // 2. Exchange. After this the old bundle sits at `sibling`.
        var swapped = false
        do {
            try fileSystem.swap(sibling, target)
            swapped = true
        } catch {
            do {
                // Fallback for volumes without RENAME_SWAP: two renames, undone if the second fails.
                try fileSystem.move(target, to: backup)
                do { try fileSystem.move(sibling, to: target) } catch {
                    try fileSystem.move(backup, to: target)
                    try? fileSystem.remove(sibling)
                    throw UpdateError.rolledBack("rename: \(error)")
                }
                try finish(previous: previous, incoming: incoming, target: target, backup: backup, name: name, check: admit, oldLocation: nil)
                return InstallReceipt(installed: incoming, previous: previous, backup: backup)
            } catch let e as UpdateError { throw e } catch {
                try? fileSystem.remove(sibling)
                throw UpdateError.installFailed("\(error)")
            }
        }
        assert(swapped)
        try finish(previous: previous, incoming: incoming, target: target, backup: backup, name: name, check: admit, oldLocation: sibling)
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
            if let old = oldLocation { try retire(old, to: backup) }
        } catch {
            // Roll back: put the previous bundle back at the target.
            if let old = oldLocation {
                do {
                    try fileSystem.swap(old, target)
                    try? fileSystem.remove(old)
                } catch { throw UpdateError.installFailed("rollback swap failed: \(error); previous version is at \(old.path)") }
            } else {
                let failed = target.deletingLastPathComponent().appendingPathComponent(".\(name).oc-failed")
                do {
                    try fileSystem.move(target, to: failed)
                    try fileSystem.move(backup, to: target)
                    try? fileSystem.remove(failed)
                } catch { throw UpdateError.installFailed("rollback failed: \(error); previous version is at \(backup.path)") }
            }
            throw UpdateError.rolledBack("\(error)")
        }
        prune(name: name, current: backup)
        removeLeftovers(beside: target, name: name)
    }

    /// Moves the replaced version into the backup folder. That lies in the person's home folder, which can be on another volume, where nothing
    /// can be renamed to: then it is copied, under a hidden name until it is whole.
    private func retire(_ old: URL, to backup: URL) throws {
        try? fileSystem.remove(backup)
        do { try fileSystem.move(old, to: backup) } catch FileSystemError.io(_, code: EXDEV) {
            let part = hidden(Self.partPrefix)
            do {
                try fileSystem.copy(old, to: part)
                try fileSystem.move(part, to: backup)
            } catch {
                try? fileSystem.remove(part)
                throw error
            }
            try? fileSystem.remove(old)
        }
    }

    private func hidden(_ prefix: String) -> URL { backupDirectory.appendingPathComponent("\(prefix)\(UUID().uuidString.prefix(8)).app") }
    /// A kept version while it is put back, and one that is not copied to the end yet.
    private static let restorePrefix = ".restore-"
    private static let partPrefix = ".part-"

    /// Best effort: the copies that an install or a restore cut short (a crash, a power cut) left behind, hidden and each a whole app.
    /// After a good install none of them is the version to go back to.
    private func removeLeftovers(beside target: URL, name: String) {
        let places = [
            (target.deletingLastPathComponent(), ".\(name).oc-new-"), (backupDirectory, Self.restorePrefix), (backupDirectory, Self.partPrefix)
        ]
        for (folder, prefix) in places {
            for entry in (try? fileSystem.list(folder)) ?? [] where entry.lastPathComponent.hasPrefix(prefix) { try? fileSystem.remove(entry) }
        }
    }

    /// Best effort: a backup folder that cannot be listed leaves the old copies in place and does not fail the install.
    /// The copy just retired (`current`) always counts as the newest, whatever the time stamps of the others say.
    private func prune(name: String, current: URL) {
        guard let all = try? fileSystem.list(backupDirectory) else { return }
        let mine = all.filter { $0.lastPathComponent.hasPrefix(name + "-") && $0.pathExtension == "app" }
        let isCurrent = { (url: URL) in url.lastPathComponent == current.lastPathComponent }
        let ordered = mine.sorted { isCurrent($0) != isCurrent($1) ? isCurrent($0) : modified($0) > modified($1) }
        for old in ordered.dropFirst(keep) { try? fileSystem.remove(old) }
    }

    private func modified(_ url: URL) -> Date { (try? fileSystem.attributes(url).modified) ?? .distantPast }

    /// The kept copy that "go back" would restore over `target`: the one with the highest build. nil when none is kept. A restore that was cut
    /// short left it under its hidden name, unless that is the version it had put in place.
    public func previous(for target: URL) throws -> URL? {
        let name = target.deletingPathExtension().lastPathComponent
        let all: [URL]
        do { all = try fileSystem.list(backupDirectory) } catch FileSystemError.notFound { return nil }
        let installed = try? BundleInfo.read(from: target)
        let candidates = all.filter { copy in
            guard copy.pathExtension == "app" else { return false }
            guard copy.lastPathComponent.hasPrefix(Self.restorePrefix) else { return copy.lastPathComponent.hasPrefix(name + "-") }
            return (try? BundleInfo.read(from: copy)).map { $0 != installed } ?? false
        }
        return candidates.max { ((try? BundleInfo.read(from: $0).build) ?? 0) < ((try? BundleInfo.read(from: $1).build) ?? 0) }
    }

    /// Restores the kept previous version over `target` (the user-triggered "go back").
    /// - Parameter admit: the admission decision, run as for `install`. Required, because the backup folder is user-writable and needs the
    ///   same admission as an update; throwing refuses the restore and puts the backup back.
    public func restorePrevious(over target: URL, admit: (URL) throws -> Void) throws -> InstallReceipt {
        let found: URL?
        do { found = try previous(for: target) } catch { throw UpdateError.installFailed("the backup folder cannot be listed: \(error)") }
        guard let latest = found else { throw UpdateError.noPreviousVersion }
        // Reuse the normal path: the bad current version becomes the new backup.
        let staging = hidden(Self.restorePrefix)
        try fileSystem.move(latest, to: staging)
        let receipt: InstallReceipt
        do { receipt = try install(new: staging, over: target, admit: admit) } catch {
            do { try fileSystem.move(staging, to: latest) } catch let moveError {
                // The staging folder is now the only copy of the previous version: keep it and say where it is.
                throw UpdateError.installFailed("\(error); the previous version could not be put back (\(moveError)) and is kept at \(staging.path)")
            }
            throw error
        }
        try? fileSystem.remove(staging)
        return receipt
    }
}
