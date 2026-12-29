import FileSystemPort
import Foundation
import PolicyWire

/// The filter's own copy of the fail mode it learned last, so that an extension that starts before the service, after a restart of the Mac for
/// one, keeps to the user's choice instead of allowing everything until the service answers. One word, no secret.
struct SavedFailMode: Sendable {
    /// Longer than any mode's name. A larger file is not one of ours.
    private static let maximumBytes = 64
    let url: URL
    let fileSystem: any FileSystem

    /// Beside the service's own stores; the extension runs as root, unsandboxed.
    static let live = SavedFailMode(url: URL(fileURLWithPath: "/Library/Application Support/OpenConnection/filter-fail-mode"), fileSystem: LiveFileSystem())

    /// Nil when nothing was saved, the file cannot be read, or this version does not know the mode: the filter then allows, as on a first start.
    func load() -> FilterFailMode? {
        do {
            guard let data = try fileSystem.readIfPresent(url), data.count <= Self.maximumBytes else { return nil }
            let mode = FilterFailMode(rawValue: String(decoding: data, as: UTF8.self))
            return FilterFailMode.known.contains(mode) ? mode : nil
        } catch {
            Log.error(.filter, "the saved fail mode could not be read", detail: "\(error)")
            return nil
        }
    }

    func save(_ mode: FilterFailMode) {
        do {
            try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
            try fileSystem.replace(url, with: Data(mode.rawValue.utf8), mode: 0o600, durable: true)
        } catch { Log.error(.filter, "the fail mode could not be saved for the next start", detail: "\(error)") }
    }
}
