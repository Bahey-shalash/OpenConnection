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
    public init(timeout: TimeInterval = 300, maximumUnpackedBytes: Int64 = 2 * 1024 * 1024 * 1024) {
        self.timeout = timeout
        self.maximumUnpackedBytes = maximumUnpackedBytes
    }
    public func unpack(archive: URL, into destination: URL) throws {
        try Self.run(
            URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", archive.path, destination.path], watching: destination,
            timeout: timeout, maximumBytes: maximumUnpackedBytes)
    }

    /// Runs `executable`, waits for it up to `timeout`, and refuses when the files under `watching` grow past `maximumBytes`
    /// (checked while it runs and once more after it ends). Internal so tests can run a stand-in program.
    static func run(_ executable: URL, arguments: [String], watching: URL, timeout: TimeInterval, maximumBytes: Int64) throws {
        let fm = FileManager.default
        let log = fm.temporaryDirectory.appendingPathComponent("oc-unpack-\(UUID().uuidString).log")
        guard fm.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]), let errors = try? FileHandle(forWritingTo: log)
        else { throw UpdateError.unarchiveFailed("cannot create a log file for the unpacker") }
        defer {
            try? errors.close()
            try? fm.removeItem(at: log)
        }
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        p.standardError = errors
        p.standardOutput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { throw UpdateError.unarchiveFailed("\(error)") }
        let deadline = Date().addingTimeInterval(timeout)
        var refusal: String?
        while exited.wait(timeout: .now() + 0.2) == .timedOut {
            if Date() >= deadline {
                refusal = "the unpacker did not finish within \(Int(timeout)) seconds"
            } else if size(of: watching, over: maximumBytes) > maximumBytes {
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
        guard size(of: watching, over: maximumBytes) <= maximumBytes else {
            throw UpdateError.unarchiveFailed("the download unpacks to more than \(maximumBytes) bytes")
        }
    }

    /// Sum of the regular files under `directory`, not following links. Stops counting once the sum passes `limit`.
    static func size(of directory: URL, over limit: Int64) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
            if total > limit { break }
        }
        return total
    }
}

enum BundleFinder {
    /// Exactly one top-level .app is accepted; anything else is refused.
    static func findApp(in directory: URL) throws -> URL {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let apps = items.filter { $0.pathExtension == "app" }
        guard !apps.isEmpty else { throw UpdateError.noAppBundle }
        guard apps.count == 1 else { throw UpdateError.ambiguousAppBundle }
        return apps[0]
    }
}
