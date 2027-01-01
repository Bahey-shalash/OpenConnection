import Foundation
import Observation
import PolicyWire

/// What each app sent and received in the last five minutes, for the menu bar panel. A connection only knows what it moved since it was opened,
/// which may have been days ago.
@MainActor @Observable final class RecentApps {
    nonisolated static let seconds: Int64 = 300
    /// The panel is open. Nobody else needs the sums, so they are read only then.
    var isWanted = false { didSet { if !isWanted { traffic = nil } } }
    /// By the path of the program, nil before the service answered.
    private(set) var traffic: [String: TrafficCounter]?

    func refresh(from source: (any TrafficSource)?, userScope: MonitorUserScope) async {
        guard isWanted, let source else { return }
        // The most that the service gives at once.
        var query = TrafficTopQuery(dimension: .process, windowSeconds: Self.seconds, metric: .totalBytes, limit: 1_000)
        if userScope == .all { query.includeOtherUsers = true }
        let apps = try? await source.top(query)
        // The panel was closed meanwhile.
        guard isWanted else { return }
        traffic = apps.map { apps in
            Dictionary(apps.map { ($0.name, TrafficCounter(sent: $0.totals.bytesOut, received: $0.totals.bytesIn)) }, uniquingKeysWith: { first, _ in first })
        }
    }
    /// An app's row with what it moved in the five minutes. Until the service answered it keeps the sums of its connections.
    func withItsTraffic(_ row: MonitorRow) -> MonitorRow {
        guard let traffic, let program = row.program else { return row }
        var row = row
        let moved = traffic[program] ?? TrafficCounter()
        (row.sent, row.received) = (moved.sent, moved.received)
        return row
    }
}
