import CryptoKit
import Foundation

/// The version before the current one, kept beside each encrypted file, and the step back to it when the file is damaged. Without it one
/// bad block keeps the service from starting, and with the service goes every rule.
///
/// `<file>.previous` is a second name for the file a save replaces, so keeping it costs no write. A damaged file is never changed: it stays
/// as `<file>.damaged` until another one is found.
public enum PreviousVersion {
    public static func previous(_ url: URL) -> URL { url.appendingPathExtension("previous") }
    static func damaged(_ url: URL) -> URL { url.appendingPathExtension("damaged") }

    /// Whether `error` says that the bytes of a file are bad. A missing or wrong key, a file of a newer version and a file that cannot be
    /// read now are not damage: the current file is right, and going back would drop changes.
    public static func isDamage(_ error: any Error) -> Bool {
        if let error = error as? ConfigurationStoreError { return error == .malformedEnvelope }
        return error is DecodingError || error is CryptoKitError
    }

    /// Keeps the current file as the previous version. Call it before the rename that replaces the file.
    public static func keep(_ url: URL) throws { try name(url, as: previous(url)) }

    /// Forgets the previous version, for a change after which it must not come back (a new key).
    public static func drop(_ url: URL) { try? FileManager.default.removeItem(at: previous(url)) }

    /// `read` of the current file, or of the previous version when the current one is damaged or gone. The previous version takes the file's
    /// place only after it was read, so it is proven good and the key right; otherwise nothing changes on disk and the error is thrown. nil
    /// when there is neither file: a previous version alone says that there was one, so a store must not start afresh over it.
    /// - Parameter isDamage: which errors of `read` mean that the current file is no use, when more do than `isDamage(_:)` knows.
    public static func read<Value>(
        _ url: URL, isDamage: (any Error) -> Bool = PreviousVersion.isDamage, _ read: (URL) throws -> Value?
    ) throws -> (value: Value, restored: Bool)? {
        do {
            if let value = try read(url) { return (value, false) }
            guard try PrivateFile.exists(previous(url)), let value = try read(previous(url)) else { return nil }
            try name(previous(url), as: url)
            return (value, true)
        } catch {
            guard isDamage(error), let value = (try? read(previous(url))) ?? nil else { throw error }
            try name(url, as: damaged(url))
            try name(previous(url), as: url)
            return (value, true)
        }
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
        return true
    }

    /// Gives a file a further name, replacing what had it, in one step: the target is always the old file or the new one.
    private static func name(_ file: URL, as target: URL) throws {
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).tmp")
        guard link(file.path, temporary.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Renaming one of two names of the same file onto the other does nothing and leaves both, so the temporary name goes either way.
        defer { unlink(temporary.path) }
        guard rename(temporary.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
