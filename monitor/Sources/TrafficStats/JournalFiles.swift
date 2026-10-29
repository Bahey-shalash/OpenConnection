import Foundation

/// The one thing the traffic store needs that `FileSystem` does not offer: a handle that stays open on the journal and appends to
/// it batch after batch. Owned by this module so a test can make an append, a truncate or a reopen fail; everything else the stores
/// do to files goes through `FileSystem`. `LiveJournalFiles` is the only place in the package with raw file-handle calls.
protocol JournalFiles: Sendable {
    /// Opens `url` for appending, positioned at its end.
    func openAppending(_ url: URL) throws -> any JournalHandle
    /// Cuts the file to `length` bytes and syncs it (recovery drops a torn tail).
    func truncate(_ url: URL, to length: UInt64) throws
}

/// An open journal. Used by one actor only.
protocol JournalHandle: AnyObject, Sendable {
    func append(_ data: Data, sync: Bool) throws
    /// Drops everything after `length` and positions the handle there (the repair after a failed append).
    func truncate(to length: UInt64) throws
    func close()
}

struct LiveJournalFiles: JournalFiles {
    func openAppending(_ url: URL) throws -> any JournalHandle {
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.seekToEnd()
        } catch {
            try? handle.close()
            throw error
        }
        return LiveJournalHandle(handle)
    }

    func truncate(_ url: URL, to length: UInt64) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: length)
        try handle.synchronize()
    }
}

private final class LiveJournalHandle: JournalHandle, @unchecked Sendable {
    private let handle: FileHandle
    init(_ handle: FileHandle) { self.handle = handle }

    func append(_ data: Data, sync: Bool) throws {
        try handle.write(contentsOf: data)
        if sync { try handle.synchronize() }
    }

    func truncate(to length: UInt64) throws {
        try handle.truncate(atOffset: length)
        try handle.seek(toOffset: length)
    }

    func close() { try? handle.close() }
    deinit { try? handle.close() }
}
