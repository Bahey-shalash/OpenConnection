import Foundation
import PolicyCore
import TrafficStats

/// The allowed connections the filter has not reported anything about. macOS never reports the close of one that ended while it waited for its
/// verdict, so its row would stay open. Once the process that opened the socket is gone, such a connection is over: `close` says so.
///
/// A value the recorder owns. The connection is not cut: if it reports after all, because the process had handed its socket to another one,
/// its row opens again.
struct SilentFlows {
    private struct Entry {
        /// The process that opened the socket.
        let owner: String
        let openedAt: TimeInterval
        let row: TrafficEvent
        var isClosed = false
    }
    /// Least time between two looks at the processes. A quiet service is woken for none.
    static let lookInterval: TimeInterval = 60
    /// A connection this young may still report: what a process sent last goes out after its end.
    static let leastAge: TimeInterval = 60

    private var entries: [String: Entry] = [:]
    private var lookedAt: TimeInterval?

    /// An allowed connection got the row `row`.
    mutating func add(_ flow: Flow, row: TrafficEvent, at uptime: TimeInterval) {
        guard row.outcome == .allowed, row.detail != nil, let owner = (flow.helper ?? flow.process).instanceID else { return }
        entries[flow.id] = Entry(owner: owner, openedAt: uptime, row: row)
    }
    /// The filter reported the connection. Returns what opens its row again when it was closed here.
    mutating func reported(_ flowID: String, at: Int64) -> TrafficEvent? {
        guard let entry = entries.removeValue(forKey: flowID), entry.isClosed else { return nil }
        var row = entry.row
        row.at = at
        row.wasCounted = true
        return row
    }
    func isClosed(_ flowID: String) -> Bool { entries[flowID]?.isClosed == true }
    mutating func remove(_ flowID: String) { entries.removeValue(forKey: flowID) }
    mutating func removeAll() { entries.removeAll() }

    /// The connections whose process has ended; one whose process may still run is left alone. Each process is asked about once.
    mutating func ended(at uptime: TimeInterval, isAlive: (String) -> Bool?) -> [String] {
        guard !entries.isEmpty, lookedAt.map({ uptime - $0 >= Self.lookInterval }) ?? true else { return [] }
        lookedAt = uptime
        var gone: [String: Bool] = [:]
        return entries.filter { _, entry in
            guard !entry.isClosed, uptime - entry.openedAt >= Self.leastAge else { return false }
            let isGone = gone[entry.owner] ?? (isAlive(entry.owner) == false)
            gone[entry.owner] = isGone
            return isGone
        }.map(\.key)
    }
    /// Closes the row of a connection that is still silent, at the time it was last heard of.
    mutating func close(_ flowID: String) -> TrafficEvent? {
        guard let entry = entries[flowID], !entry.isClosed else { return nil }
        entries[flowID]?.isClosed = true
        return .close(at: entry.row.at, connectionID: flowID, userID: entry.row.userID)
    }
}
