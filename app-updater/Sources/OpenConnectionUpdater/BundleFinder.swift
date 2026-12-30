import FileSystemPort
import Foundation

/// Finds the one app bundle in an unpacked archive.
enum BundleFinder {
    /// Exactly one top-level .app is accepted; anything else is refused. A link named like an app is none: the checks would read the app
    /// behind it, and the link would be installed.
    static func findApp(in directory: URL, fileSystem: any FileSystem) throws -> URL {
        let items = (try? fileSystem.list(directory)) ?? []
        let apps = items.filter { $0.pathExtension == "app" && (try? fileSystem.attributes($0).kind) == .directory }
        guard !apps.isEmpty else { throw UpdateError.noAppBundle }
        guard apps.count == 1 else { throw UpdateError.ambiguousAppBundle }
        return apps[0]
    }
}
