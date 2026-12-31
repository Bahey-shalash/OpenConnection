import CryptoKit
import Foundation

/// What stands in for an encrypted file that is damaged. Without it one bad block keeps the service from starting, and with the service goes
/// every rule.
///
/// Three files lie beside each file, and they are tried in this order:
/// - `<file>.copy`: the same version a second time, in its own place on the disk. With it nothing is lost.
/// - `<file>.previous`: the version before the last change, a second name for the file a save replaced, so keeping it costs no write.
/// - `<file>.damaged`: what was taken out of force last. It is never changed. After a step back it can be good, and then it is the last resort.
public enum PreviousVersion {
    public static func previous(_ url: URL) -> URL { url.appendingPathExtension("previous") }
    static func copy(_ url: URL) -> URL { url.appendingPathExtension("copy") }
    static func damaged(_ url: URL) -> URL { url.appendingPathExtension("damaged") }

    /// Whether `error` says that the bytes of a file are bad, or that the disk cannot give them back. A missing or wrong key, a file of a newer
    /// version and a file that may not be read are not damage: the current file is right, and going back would drop changes.
    public static func isDamage(_ error: any Error) -> Bool {
        if let error = error as? ConfigurationStoreError { return error == .malformedEnvelope }
        return error is DecodingError || error is CryptoKitError || isBadPlace(error)
    }
    /// A bad place on the disk is an I/O error, most often inside the error of the framework that read the file.
    private static func isBadPlace(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain, error.code == Int(EIO) { return true }
        return error.underlyingErrors.contains(where: isBadPlace)
    }

    /// Keeps the current file as the previous version. Call it before the rename that replaces the file.
    public static func keep(_ url: URL) throws { try name(url, as: previous(url)) }

    /// Forgets the previous version and the one set aside, for a change after which they must not come back (a new key).
    public static func drop(_ url: URL) {
        for old in [previous(url), damaged(url)] { try? FileManager.default.removeItem(at: old) }
    }

    /// Writes the current file a second time, unless the copy is up to date. Without space for it the service goes on with one, and an old copy
    /// goes: it would take the last change back without a word.
    public static func double(_ url: URL) {
        guard !FileManager.default.contentsEqual(atPath: url.path, andPath: copy(url).path) else { return }
        do { try PrivateFile.write(Data(contentsOf: url), to: copy(url), isDurable: false) } catch { unlink(copy(url).path) }
    }
    /// After another version came into force. A file that has no copy, such as the service's own settings, gets none.
    private static func changed(_ url: URL) { if FileManager.default.fileExists(atPath: copy(url).path) { double(url) } }

    /// `read` of the current file or, when that is damaged or gone, of the first of the others that can be read. It takes the file's place only
    /// after it was read, so it is proven good and the key right; otherwise nothing changes on disk and the error is thrown. `restored` says that
    /// it is an earlier version, so that a change can be missing. nil when there is none of them: an earlier version alone says that there was a
    /// file, so a store must not start afresh over it.
    /// - Parameter isDamage: which errors of `read` mean that the current file is no use, when more do than `isDamage(_:)` knows.
    public static func read<Value>(
        _ url: URL, isDamage: (any Error) -> Bool = PreviousVersion.isDamage, _ read: (URL) throws -> Value?
    ) throws -> (value: Value, restored: Bool)? {
        removeLeftovers(of: url)
        var failure: (any Error)?
        do { if let value = try read(url) { return (value, false) } } catch {
            guard isDamage(error) else { throw error }
            failure = error
        }
        for other in [copy(url), previous(url), damaged(url)] {
            do {
                guard try PrivateFile.exists(other), let value = try read(other) else { continue }
                if failure != nil, other != damaged(url), try PrivateFile.exists(url) { try name(url, as: damaged(url)) }
                // A power cut can come between a save and its copy. The copy is then the version before the change, as `previous` is.
                let isEarlier = other != copy(url) || FileManager.default.contentsEqual(atPath: other.path, andPath: previous(url).path)
                // The copy moves, because with two names of one file a bad place on the disk would take both.
                if other == copy(url) {
                    try move(other, to: url)
                    double(url)
                } else {
                    try name(other, as: url)
                    changed(url)
                }
                return (value, isEarlier)
            } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
        return nil
    }

    /// Puts the version before the last change in force although the current file can be read: for a service that keeps crashing with it. The
    /// current one stays as `<file>.damaged`. Returns false, and changes nothing, when `read` cannot use both versions, when they are the same,
    /// or when `refuses` says the earlier one must not come back.
    public static func goBack<Value>(_ url: URL, _ read: (URL) throws -> Value?, unless refuses: (_ current: Value, _ earlier: Value) -> Bool) throws -> Bool {
        guard let current = (try? read(url)) ?? nil, let earlier = (try? read(previous(url))) ?? nil,
            !FileManager.default.contentsEqual(atPath: url.path, andPath: previous(url).path), !refuses(current, earlier)
        else { return false }
        try name(url, as: damaged(url))
        try name(previous(url), as: url)
        changed(url)
        return true
    }

    /// Gives a file a further name, replacing what had it, in one step: the target is always the old file or the new one.
    private static func name(_ file: URL, as target: URL) throws {
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).tmp")
        guard link(file.path, temporary.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Renaming one of two names of the same file onto the other does nothing and leaves both, so the temporary name goes either way.
        defer { unlink(temporary.path) }
        try move(temporary, to: target)
    }
    private static func move(_ file: URL, to target: URL) throws {
        guard rename(file.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Removes the temporary files of saves that a crash cut short, of the file and of those beside it. Nothing else saves while a store starts.
    private static func removeLeftovers(of url: URL) {
        let folder = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for file in [url, copy(url), previous(url), damaged(url)] {
            let start = ".\(file.lastPathComponent)."
            // Only a UUID stands between, so that the files of another store whose name goes on from this one's stay.
            for name in names where name.hasPrefix(start) && name.hasSuffix(".tmp") && UUID(uuidString: String(name.dropFirst(start.count).dropLast(4))) != nil
            {
                unlink(folder.appendingPathComponent(name).path)
            }
        }
    }
}
