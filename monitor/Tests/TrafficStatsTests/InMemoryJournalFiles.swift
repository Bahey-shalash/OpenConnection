import FileSystemPort
import Foundation
import PortsTestSupport

@testable import TrafficStats

/// The journal port over an `InMemoryFileSystem`, with its own faults: an open, an append (whole or torn half way) or a truncate that
/// fails. Everything else a store does goes through the same in-memory file system, so one test can mix both kinds of fault.
final class InMemoryJournalFiles: JournalFiles, @unchecked Sendable {
    enum Fault { case open, append, tornAppend, truncate }

    struct Refused: Error {}

    private let files: InMemoryFileSystem
    private let lock = NSLock()
    private var faults: [Fault] = []

    init(_ files: InMemoryFileSystem) { self.files = files }

    func failNext(_ fault: Fault) { lock.withLock { faults.append(fault) } }

    fileprivate func take(_ wanted: Fault...) -> Fault? {
        lock.withLock {
            guard let index = faults.firstIndex(where: { wanted.contains($0) }) else { return nil }
            return faults.remove(at: index)
        }
    }

    func openAppending(_ url: URL) throws -> any JournalHandle {
        if take(.open) != nil { throw Refused() }
        return Handle(self, files, url, position: Int(try files.attributes(url).size))
    }

    func truncate(_ url: URL, to length: UInt64) throws {
        if take(.truncate) != nil { throw Refused() }
        files.seed(url, try files.read(url).prefix(Int(length)), mode: 0o600)
    }

    private final class Handle: JournalHandle, @unchecked Sendable {
        let owner: InMemoryJournalFiles
        let files: InMemoryFileSystem
        let url: URL
        var position: Int
        var closed = false

        init(_ owner: InMemoryJournalFiles, _ files: InMemoryFileSystem, _ url: URL, position: Int) {
            self.owner = owner
            self.files = files
            self.url = url
            self.position = position
        }

        func append(_ data: Data, sync: Bool) throws {
            guard !closed else { throw Refused() }
            let fault = owner.take(.append, .tornAppend)
            if fault == .append { throw Refused() }
            let piece = fault == .tornAppend ? data.prefix(data.count / 2) : data
            let stored = try files.read(url).prefix(position)
            files.seed(url, stored + piece, mode: 0o600)
            position += piece.count
            if fault != nil { throw Refused() }
        }

        func truncate(to length: UInt64) throws {
            guard !closed else { throw Refused() }
            if owner.take(.truncate) != nil { throw Refused() }
            files.seed(url, try files.read(url).prefix(Int(length)), mode: 0o600)
            position = Int(length)
        }

        func close() { closed = true }
    }
}
