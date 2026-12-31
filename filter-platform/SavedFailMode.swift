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

    /// What is on disk: nothing saved yet (a first start, which keeps the default: open), a valid record, or a damaged copy.
    enum Loaded: Equatable, Sendable {
        case none
        case valid(Record)
        case damaged
    }

    /// A file that cannot be read, is too large or does not parse, or holds a protection this version does not know, is damaged. A fail mode
    /// this version does not know is kept as it is (it allows, as any unknown mode does), so a newer version's choice is not taken for damage.
    /// A damaged copy says nothing about what the person wanted, so it is no reason to take the Mac off the network by itself (owner decision
    /// 1): the caller starts open, or closed only when the owner chose Block until the service answers (`FailModeState`).
    func load() -> Loaded {
        let data: Data?
        do {
            data = try fileSystem.readIfPresent(url)
        } catch {
            Log.error(.filter, "the saved filter state could not be read", detail: "\(error)")
            return .damaged
        }
        guard let data else { return .none }
        // A copy written before this version kept only the fail mode, and was the protection `open`.
        if data.count <= Self.maximumBytes, let legacy = String(data: data, encoding: .utf8), FilterFailMode.known.contains(FilterFailMode(rawValue: legacy)) {
            return .valid(Record(protection: .open, setting: FilterFailMode(rawValue: legacy)))
        }
        guard data.count <= Self.maximumBytes else { return damaged("it is larger than a saved state can be") }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data), let protection = FilterProtection(rawValue: wire.protection) else {
            return damaged("it does not hold a saved state")
        }
        return .valid(Record(protection: protection, setting: FilterFailMode(rawValue: wire.failMode)))
    }

    /// The file beside the saved state that holds the damaged-state default (`FilterDamagedDefault`), kept apart because it is what a damaged
    /// saved state is replaced with.
    var damagedDefaultURL: URL { url.deletingLastPathComponent().appendingPathComponent("filter-damaged-state-default") }

    /// The owner's answer to the launch question, or nil while there is none: nothing saved, or the saved word is unreadable or unknown.
    func loadDamagedDefault() -> FilterDamagedDefault? {
        guard let data = try? fileSystem.readIfPresent(damagedDefaultURL), data.count <= 16,
            let word = String(data: data, encoding: .utf8), FilterDamagedDefault.known.contains(FilterDamagedDefault(rawValue: word))
        else { return nil }
        return FilterDamagedDefault(rawValue: word)
    }

    /// Whether it is on disk now.
    @discardableResult func saveDamagedDefault(_ value: FilterDamagedDefault) -> Bool {
        do {
            try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
            try fileSystem.replace(damagedDefaultURL, with: Data(value.rawValue.utf8), mode: 0o600, durable: true)
            return true
        } catch {
            Log.error(.filter, "the damaged-state default could not be saved", detail: "\(error)")
            return false
        }
    }

    /// Whether it is on disk now.
    @discardableResult func save(_ record: Record) -> Bool {
        do {
            try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
            let wire = Wire(protection: record.protection.rawValue, failMode: record.setting.rawValue)
            let data = try JSONEncoder().encode(wire)
            try fileSystem.replace(url, with: data, mode: 0o600, durable: true)
            return true
        } catch {
            Log.error(.filter, "the filter state could not be saved for the next start", detail: "\(error)")
            return false
        }
    }

    private func damaged(_ reason: String) -> Loaded {
        Log.error(.filter, "the saved filter state is damaged (\(reason))")
        return .damaged
    }
}
