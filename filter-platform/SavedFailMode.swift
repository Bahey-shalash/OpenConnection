import FileSystemPort
import Foundation
import PolicyWire

/// The filter's own copy of the protection and fail mode it learned last, so that an extension that starts before the service, after a restart
/// of the Mac for one, keeps the user's policy instead of allowing everything until the service answers (F-02). A small JSON object.
struct SavedFailMode: Sendable {
    /// What is kept: the protection (`open`, `ask` or `closed`) and the mode for flows without a decision.
    struct Record: Equatable, Sendable {
        let protection: FilterProtection
        let setting: FilterFailMode
        /// The safe mode a damaged or unreadable copy starts in: nothing without a decision is allowed.
        static let safe = Record(protection: .closed, setting: .denyAll)
    }
    /// Longer than any saved object. A larger file is damaged.
    private static let maximumBytes = 256
    private struct Wire: Codable {
        let protection: String
        let failMode: String
    }
    let url: URL
    let fileSystem: any FileSystem

    /// Beside the service's own stores; the extension runs as root, unsandboxed.
    static let live = SavedFailMode(url: URL(fileURLWithPath: "/Library/Application Support/OpenConnection/filter-fail-mode"), fileSystem: LiveFileSystem())

    /// Nil when nothing was saved yet (a first start, which keeps the default: open). A file that cannot be read, is too large or does not
    /// parse, or holds a protection this version does not know, is damaged and gives `Record.safe`. A fail mode this version does not know
    /// is kept as it is (it allows, as any unknown mode does), so a newer version's choice is not taken for damage.
    func load() -> Record? {
        let data: Data?
        do {
            data = try fileSystem.readIfPresent(url)
        } catch {
            Log.error(.filter, "the saved filter state could not be read, so the safe mode is used", detail: "\(error)")
            return .safe
        }
        guard let data else { return nil }
        // A copy written before this version kept only the fail mode, and was the protection `open`.
        if data.count <= Self.maximumBytes, let legacy = String(data: data, encoding: .utf8), FilterFailMode.known.contains(FilterFailMode(rawValue: legacy)) {
            return Record(protection: .open, setting: FilterFailMode(rawValue: legacy))
        }
        guard data.count <= Self.maximumBytes else { return damaged("it is larger than a saved state can be") }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data), let protection = FilterProtection(rawValue: wire.protection) else {
            return damaged("it does not hold a saved state")
        }
        return Record(protection: protection, setting: FilterFailMode(rawValue: wire.failMode))
    }

    func save(_ record: Record) {
        do {
            try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
            let wire = Wire(protection: record.protection.rawValue, failMode: record.setting.rawValue)
            let data = try JSONEncoder().encode(wire)
            try fileSystem.replace(url, with: data, mode: 0o600, durable: true)
        } catch { Log.error(.filter, "the filter state could not be saved for the next start", detail: "\(error)") }
    }

    private func damaged(_ reason: String) -> Record {
        Log.error(.filter, "the saved filter state is damaged (\(reason)), so the safe mode is used")
        return .safe
    }
}
