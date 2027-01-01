import Clocks
import FileSystemPort
import Foundation
import PolicyCore
import PolicyWire
import Synchronization

/// The service's own record of what programs other than the app did or tried, and of when the app permitted it. It lies in the service's
/// folder, which only root can write, and no call clears it. A call that comes again within the hour is counted on its line, so a program
/// that polls cannot push the rest out.
public final class ProgramAccessLog: Sendable {
    private struct State {
        /// In the order of their first time.
        var entries: [ProgramAccessEntry]
        /// When the next save is due; nil while everything is on disk.
        var saveAt: Int64?
    }
    static let maximumEntries = 1_000
    static let repeatWindow: Int64 = 3_600
    /// How long a line that only counted up waits for its save.
    static let countDelay: Int64 = 60
    private let state: Mutex<State>
    private let url: URL
    private let clock: any WallClock
    private let fileSystem: any FileSystem
    private let onWork: @Sendable () -> Void

    /// - Parameter onWork: called when the record has to be saved earlier than before (`secondsUntilDue`).
    public init(url: URL, clock: any WallClock, fileSystem: any FileSystem, onWork: @escaping @Sendable () -> Void = {}) {
        self.url = url
        self.clock = clock
        self.fileSystem = fileSystem
        self.onWork = onWork
        var entries: [ProgramAccessEntry] = []
        if fileSystem.exists(url) {
            do { entries = try JSONDecoder().decode([ProgramAccessEntry].self, from: fileSystem.read(url)) } catch {
                Log.error(.config, "The record of program access could not be read and begins anew")
            }
        }
        state = Mutex(State(entries: entries))
    }

    /// Latest first.
    public var entries: [ProgramAccessEntry] {
        state.withLock { $0.entries }.sorted { ($0.lastTime, $0.time) > ($1.lastTime, $1.time) }
    }

    func note(
        _ operation: AgentOperation, by actor: ConfigurationActor, changes: [String]? = nil, outcome: ProgramAccessEntry.Outcome,
        permitted: ProgramAccessEntry.Permission? = nil
    ) {
        guard let userID = actor.userID else { return }
        let now = seconds
        let entry = ProgramAccessEntry(
            time: now, userID: userID, origin: actor.origin, operation: operation, changes: changes, outcome: outcome, permitted: permitted)
        let isSooner = state.withLock { state in
            let before = state.saveAt ?? .max
            let known = state.entries.lastIndex { $0.repeats(entry) && $0.time <= now && now - $0.time < Self.repeatWindow }
            if let known, permitted == nil {
                state.entries[known].count += 1
                state.entries[known].lastTime = now
                state.saveAt = min(state.saveAt ?? .max, now + Self.countDelay)
            } else {
                state.entries.append(entry)
                if state.entries.count > Self.maximumEntries { state.entries.removeFirst(state.entries.count - Self.maximumEntries) }
                state.saveAt = now
            }
            return (state.saveAt ?? .max) < before
        }
        if isSooner { onWork() }
    }

    /// Seconds until the record has to be saved; nil while everything is on disk.
    public var secondsUntilDue: TimeInterval? {
        state.withLock { $0.saveAt }.map { TimeInterval(min(max($0 - seconds, 0), Self.countDelay)) }
    }
    /// Writes the record when a line is due. The host calls it when it is.
    public func saveDue() { save(dueAt: seconds) }
    /// Writes whatever is not on disk yet, when the host stops.
    public func saveAll() { save(dueAt: .max) }

    private var seconds: Int64 { Int64(clock.now().timeIntervalSince1970) }
    private func save(dueAt time: Int64) {
        let due = state.withLock { state -> [ProgramAccessEntry]? in
            // Nothing waits longer than the delay, unless the clock was set back since.
            guard let saveAt = state.saveAt, saveAt <= time || saveAt - Self.countDelay > time else { return nil }
            state.saveAt = nil
            return state.entries
        }
        guard let due else { return }
        do { try fileSystem.replace(url, with: JSONEncoder().encode(due), mode: 0o600, durable: false) } catch {
            Log.error(.config, "The record of program access could not be saved", detail: "\(error)")
            state.withLock { $0.saveAt = $0.saveAt ?? seconds + Self.countDelay }
        }
    }
}
