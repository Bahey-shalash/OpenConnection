import Foundation
import PolicyWire

/// Asks the service how the filter recognised the programs, and hands it on when it changed. What else the service answers says whether there
/// is anything new, so one that has no such call is never asked.
@MainActor final class SeenProgramReader {
    var onChange: (([SeenProgram]) -> Void)?
    private var revision: UUID?
    /// Counts the changes of the source: what one service saw says nothing about the filter of the next.
    private var sources = 0

    func forget() {
        revision = nil
        sources += 1
        onChange?([])
    }
    func read(_ current: UUID, from traffic: any TrafficSource) async {
        guard current != revision else { return }
        let source = sources
        guard let reply = try? await traffic.seenPrograms(SeenProgramsQuery(known: revision)), source == sources else { return }
        if let programs = reply.programs { onChange?(programs) }
        revision = reply.revision
    }
}
