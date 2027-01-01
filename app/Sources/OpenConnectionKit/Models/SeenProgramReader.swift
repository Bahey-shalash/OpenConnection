import Foundation
import PolicyWire

/// Asks the service with each poll of the monitor how the filter recognised the programs, and hands it on when it changed.
@MainActor final class SeenProgramReader {
    var onChange: (([SeenProgram]) -> Void)?
    private var revision: UUID?
    /// Counts the changes of the source: what one service saw says nothing about the filter of the next.
    private var sources = 0
    /// When the source last had no answer: an older service has none at all, and is not asked with every poll.
    private var refusedAt: TimeInterval?
    private static let retry: TimeInterval = 300

    func forget() {
        (revision, refusedAt) = (nil, nil)
        sources += 1
        onChange?([])
    }
    /// - Parameter uptime: the time on a clock that is never set.
    func read(from traffic: any TrafficSource, uptime: TimeInterval) async {
        if let refusedAt, uptime - refusedAt < Self.retry { return }
        let source = sources
        do {
            let reply = try await traffic.seenPrograms(SeenProgramsQuery(known: revision))
            guard source == sources else { return }
            if let programs = reply.programs { onChange?(programs) }
            (revision, refusedAt) = (reply.revision, nil)
        } catch { if source == sources { refusedAt = uptime } }
    }
}
