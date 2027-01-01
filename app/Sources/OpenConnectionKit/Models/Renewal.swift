import FileSystemPort
import Foundation
import PolicyCore

/// When it is worth replacing the running app by a fresh copy of itself. Closing the windows frees what they showed, but MapKit and SwiftUI
/// keep caches and scattered pages: about 115 MB where a fresh start takes 24. Only a new process gets all of that back. A second process for
/// the windows would too, but it would need its own trusted connection to the service and a copy of every model, and would cost more while a
/// window is open.
struct RenewalPolicy: Equatable, Sendable {
    /// How far above a fresh start the app has to be.
    static let excess: UInt64 = 12 << 20
    /// What a renewal has to bring to be worth another one.
    static let worthwhile: UInt64 = 8 << 20
    /// A fresh start's footprint until this Mac's own was measured. Where it is larger, the first renewal finds out and stays the only one.
    static let assumedFresh: UInt64 = 28 << 20

    /// What this process used shortly after a start without a window.
    private(set) var fresh: UInt64?
    /// What the process before this one used when it gave way; nil when the app was started in another way.
    var before: UInt64?

    mutating func measured(fresh footprint: UInt64) { fresh = footprint }

    /// The last renewal brought too little, so no other one is tried by this process.
    var lastOneFailed: Bool {
        guard let before, let fresh else { return false }
        return fresh + Self.worthwhile > before
    }
    func isWorthIt(at footprint: UInt64) -> Bool { !lastOneFailed && footprint >= (fresh ?? Self.assumedFresh) + Self.excess }
}

/// What the old process leaves for the new one, beside what is saved anyway: what it already said, and the pages as the person left them.
/// Any program of the user can write such a note and start the app with it, so it holds nothing that lets a connection through.
struct RenewalNote: Codable, Equatable, Sendable {
    /// The process that wrote it. The new one takes only the note of the process it replaces.
    var process: Int32
    var footprint: UInt64
    /// Connections up to here had their notification or sound.
    var connectionsSeenUntil: Date?
    /// Blocked connections up to here had their moment in the menu bar.
    var blockedShownUpTo: Date?
    /// Blocklists whose failing updates were reported.
    var reportedLists: Set<String> = []
    /// The network this Mac is in, when the person put off the question about it.
    var networkDecidedLater: NetworkMatch?
    var pages = PageMemory()
    /// What was typed for something new and not made yet. A form only shows it; nothing of it holds until the person saves.
    var newRule: RuleDraft?
    var newProfile: NewProfileForm?
    var newGroup: NewGroupForm?
}

/// The note's file, next to the app's other files and as private. It exists only for the moment of the change.
struct RenewalNoteFile {
    let url: URL
    let fileSystem: any FileSystem

    func write(_ note: RenewalNote) throws {
        try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
        try fileSystem.replace(url, with: JSONEncoder().encode(note), mode: 0o600, durable: false)
    }
    func remove() { try? fileSystem.remove(url) }
    /// Reads the note of `process` and deletes the file. nil for another process's note, and for one written by another version.
    func take(from process: Int32) -> RenewalNote? {
        defer { remove() }
        guard let data = try? fileSystem.readIfPresent(url), let note = try? JSONDecoder().decode(RenewalNote.self, from: data) else { return nil }
        return note.process == process ? note : nil
    }
}

/// How the old process tells the new one that it takes over.
enum RenewalArgument {
    private static let name = "--take-over-from"
    static func arguments(from process: Int32) -> [String] { [name, String(process)] }
    /// The process to take over from, or nil for an ordinary start.
    static func predecessor(in arguments: [String]) -> Int32? {
        guard let at = arguments.firstIndex(of: name), at + 1 < arguments.count, let process = Int32(arguments[at + 1]), process > 1 else { return nil }
        return process
    }
    /// The switches this process was started with go along, apart from those that ask for something to be done once.
    static func environment(from switches: DevelopmentSwitches) -> [String: String] {
        let once: Set = ["OPENCONNECTION_ACTIVATE", "OPENCONNECTION_OPEN_WINDOWS"]
        return switches.all.filter { !once.contains($0.key) }
    }
}
