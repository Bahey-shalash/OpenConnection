import CryptoKit
import Foundation

/// The version before the current one, kept beside each encrypted file, and the step back to it when the file is damaged. Without it one
/// bad block keeps the service from starting, and with the service goes every rule.
///
/// `<file>.previous` is a second name for the file a save replaces, so keeping it costs no write. A damaged file is never changed: it stays
/// as `<file>.damaged` until another one is found. After a step back that one can be good, and it is the last resort when both others are bad.
///
/// Two names of one file are lost together when its place on the disk goes bad, so whatever leaves the current file with only a second name, or
/// none, writes a second copy (`double(_:)`).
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

    /// Forgets the previous version and the one set aside, for a change after which they must not come back (a new key).
    public static func drop(_ url: URL) {
        for old in [previous(url), damaged(url)] { try? FileManager.default.removeItem(at: old) }
    }

    /// Writes the current file a second time, as the previous version, when there is none or it is only another name for the current one. Without
    /// space for it the service goes on with one.
    public static func double(_ url: URL) {
        let file = FileManager.default
        func number(_ url: URL) -> Int? { (try? file.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int }
        guard let current = number(url), number(previous(url)) ?? current == current, let data = try? Data(contentsOf: url) else { return }
        try? PrivateFile.write(data, to: previous(url))
    }

    /// `read` of the current file, or of the previous version when the current one is damaged or gone, or of the one set aside when both are
    /// damaged. An earlier version takes the file's place only after it was read, so it is proven good and the key right; otherwise nothing changes
    /// on disk and the error is thrown. nil when there is neither file: a previous version alone says that there was one, so a store must not start
    /// afresh over it.
    /// - Parameter isDamage: which errors of `read` mean that the current file is no use, when more do than `isDamage(_:)` knows.
    public static func read<Value>(
        _ url: URL, isDamage: (any Error) -> Bool = PreviousVersion.isDamage, _ read: (URL) throws -> Value?
    ) throws -> (value: Value, restored: Bool)? {
        do {
            if let value = try read(url) { return (value, false) }
            guard try PrivateFile.exists(previous(url)), let value = try read(previous(url)) else { return nil }
            try name(previous(url), as: url)
            double(url)
            return (value, true)
        } catch {
            guard isDamage(error) else { throw error }
            if let value = (try? read(previous(url))) ?? nil {
                if (try? PrivateFile.exists(url)) == true { try name(url, as: damaged(url)) }
                try name(previous(url), as: url)
                double(url)
                return (value, true)
            }
            guard let value = (try? read(damaged(url))) ?? nil else { throw error }
            try name(damaged(url), as: url)
            unlink(previous(url).path)
            double(url)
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
        double(url)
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
