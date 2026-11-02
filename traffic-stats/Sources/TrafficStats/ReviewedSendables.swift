import Foundation

// The only `@unchecked Sendable` conformance of this module (FR-24). Everything else is checked by the compiler: the generation
// counters keep their value in a `Mutex` or hold only Sendable values, and the stores are actors or values. A new entry needs the
// same as this one: a reason a reviewer can check.

/// The journal handle `LiveJournalFiles` opens. Safe: `FileHandle` is not Sendable, but only `LiveJournalFiles.openAppending`
/// creates this class, and it hands it to the one `PersistentTrafficHistory` actor that asked for it, which is the only caller of
/// `append`, `truncate` and `close`. Every call on the handle therefore runs on that actor, one at a time, and the reference never
/// changes after `init`.
final class LiveJournalHandle: JournalHandle, @unchecked Sendable {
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
