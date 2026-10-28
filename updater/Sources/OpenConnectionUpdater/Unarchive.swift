import Foundation

public protocol Unarchiver {
    /// Unpacks `archive` into the (empty) directory `destination`.
    func unpack(archive: URL, into destination: URL) throws
}

/// `/usr/bin/ditto -x -k` for .zip payloads (keeps resource forks, symlinks and modes).
public struct DittoUnarchiver: Unarchiver {
    public init() {}
    public func unpack(archive: URL, into destination: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", archive.path, destination.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { throw UpdateError.unarchiveFailed("\(error)") }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw UpdateError.unarchiveFailed("ditto exit \(p.terminationStatus) \(msg)")
        }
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
