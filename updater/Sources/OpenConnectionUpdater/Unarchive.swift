import Clocks
import FileSystemPort
import Foundation

public protocol Unarchiver {
    /// Unpacks `archive` into the (empty) directory `destination`.
    func unpack(archive: URL, into destination: URL) throws
}

/// `/usr/bin/ditto -x -k` for .zip payloads (keeps resource forks, symlinks and modes).
/// The run is bounded: ditto's standard error goes to a file (a pipe read only after exit fills at about 64 KiB and blocks ditto
/// forever), it is stopped after `timeout`, and it is stopped when the unpacked files together pass `maximumUnpackedBytes`
/// (the download cap bounds only the compressed size, and a zip can expand a thousandfold).
public struct DittoUnarchiver: Unarchiver {
    public var timeout: TimeInterval
    public var maximumUnpackedBytes: Int64
    private let fileSystem: any FileSystem
    private let clock: any WallClock
    public init(
        timeout: TimeInterval = 300, maximumUnpackedBytes: Int64 = 2 * 1024 * 1024 * 1024, fileSystem: any FileSystem, clock: any WallClock
    ) {
        self.timeout = timeout
        self.maximumUnpackedBytes = maximumUnpackedBytes
        self.fileSystem = fileSystem
        self.clock = clock
    }
    public func unpack(archive: URL, into destination: URL) throws {
        try Self.run(
            URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", archive.path, destination.path], watching: destination,
            timeout: timeout, maximumBytes: maximumUnpackedBytes, fileSystem: fileSystem, clock: clock)
    }

    /// Runs `executable`, waits for it up to `timeout`, and refuses when the files under `watching` grow past `maximumBytes`
    /// (checked while it runs and once more after it ends). The timeout counts the clock's uptime, so a wall-clock change cannot
    /// cut it short or stretch it. Internal so tests can run a stand-in program.
    static func run(
        _ executable: URL, arguments: [String], watching: URL, timeout: TimeInterval, maximumBytes: Int64, fileSystem: any FileSystem,
        clock: any WallClock
    ) throws {
        let log = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("oc-unpack-\(UUID().uuidString).log")
        let errors: FileHandle
        do {
            try fileSystem.replace(log, with: Data(), mode: 0o600, durable: false)
            errors = try FileHandle(forWritingTo: log)
        } catch { throw UpdateError.unarchiveFailed("cannot create a log file for the unpacker") }
        defer {
            try? errors.close()
            try? fileSystem.remove(log)
        }
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        p.standardError = errors
        p.standardOutput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { throw UpdateError.unarchiveFailed("\(error)") }
        let deadline = clock.uptime() + timeout
        var refusal: String?
        while exited.wait(timeout: .now() + 0.2) == .timedOut {
            if clock.uptime() >= deadline {
                refusal = "the unpacker did not finish within \(Int(timeout)) seconds"
            } else if size(of: watching, over: maximumBytes, fileSystem: fileSystem) > maximumBytes {
                refusal = "the download unpacks to more than \(maximumBytes) bytes"
            }
            guard refusal != nil else { continue }
            p.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
            throw UpdateError.unarchiveFailed(refusal ?? "")
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let message = (try? FileHandle(forReadingFrom: log).read(upToCount: 4096)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) } ?? ""
            throw UpdateError.unarchiveFailed("ditto exit \(p.terminationStatus) \(message)")
        }
        guard size(of: watching, over: maximumBytes, fileSystem: fileSystem) <= maximumBytes else {
            throw UpdateError.unarchiveFailed("the download unpacks to more than \(maximumBytes) bytes")
        }
    }

    /// Sum of the regular files under `directory`, not following links. Stops counting once the sum passes `limit`.
    static func size(of directory: URL, over limit: Int64, fileSystem: any FileSystem) -> Int64 {
        var total: Int64 = 0
        var pending = [directory]
        while let next = pending.popLast() {
            for entry in (try? fileSystem.list(next)) ?? [] {
                guard let attributes = try? fileSystem.attributes(entry) else { continue }
                switch attributes.kind {
                case .directory: pending.append(entry)
                case .regular:
                    total += attributes.size
                    if total > limit { return total }
                default: break
                }
            }
        }
        return total
    }
}

enum BundleFinder {
    /// Exactly one top-level .app is accepted; anything else is refused.
    static func findApp(in directory: URL, fileSystem: any FileSystem) throws -> URL {
        let items = (try? fileSystem.list(directory)) ?? []
        let apps = items.filter { $0.pathExtension == "app" }
        guard !apps.isEmpty else { throw UpdateError.noAppBundle }
        guard apps.count == 1 else { throw UpdateError.ambiguousAppBundle }
        return apps[0]
    }
}
