import FileSystemPort
import Foundation

/// Finds the one app bundle in an unpacked archive.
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
