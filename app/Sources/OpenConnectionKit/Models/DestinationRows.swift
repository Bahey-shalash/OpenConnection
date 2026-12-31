import Foundation

/// Every recorded place as a row, and what the History page says about all of them together.
@MainActor struct DestinationTotals {
    let rows: [DestinationRow]
    /// How many sites they are, and how many programs. A row is a site as one program reaches it.
    let siteCount: Int
    let programCount: Int
    /// The choices of the two filter menus.
    let programs: [(key: String, value: String)]
    let countries: [String]

    init(_ rows: [DestinationRow]) {
        self.rows = rows
        siteCount = Set(rows.map(\.record.destination)).count
        programCount = Set(rows.map(\.record.processPath)).count
        programs = DestinationsScreenModel.programs(in: rows)
        countries = DestinationsScreenModel.countries(in: rows)
    }
}

/// The rows of the History page, kept until the places, the statuses or what the person chose change, so that a redraw makes, filters and
/// sorts nothing. The list holds up to 20,000 places.
@MainActor final class KeptDestinations {
    private let all = Kept<Int, DestinationTotals>()
    private let listed = Kept<Int, [DestinationRow]>()
    /// Counts the times the clock took a row out of the time filter.
    private var age = 0
    /// The earliest "last seen" times the shown rows are right for. nil while no time filter is on.
    private var right: ClosedRange<Date>?
    private var pick: (made: Int, selection: Set<String>, records: [DestinationRecord])?
    /// How often each was worked out. For tests.
    var timesWorkedOut: (all: Int, shown: Int) { (all.timesWorkedOut, listed.timesWorkedOut) }

    func everything(of log: DestinationLog, state: DestinationsScreenState) -> DestinationTotals {
        // The state is a copy taken outside: a letter typed in the search must not make every row again.
        all.value(for: state.statusRevision) { DestinationTotals(state.rows(of: log.records)) }
    }

    func shown(of log: DestinationLog, screen: DestinationsScreenModel, now: Date) -> [DestinationRow] {
        // Time moving on changes nothing until it passes the oldest row shown. A clock set back may bring rows again.
        if let right, let since = screen.state.timeFilter.start(before: now), !right.contains(since) {
            age += 1
            self.right = nil
        }
        return listed.value(for: age) {
            let state = screen.state
            let rows = state.visible(everything(of: log, state: state).rows, now: now)
            right = state.timeFilter.start(before: now).map { $0...max($0, rows.map(\.lastSeen).min() ?? .distantFuture) }
            return rows
        }
    }

    /// The picked places among these rows, which must be the ones `shown` just gave.
    func picked(of screen: DestinationsScreenModel, among rows: [DestinationRow]) -> [DestinationRecord] {
        let selection = screen.selection
        if selection.isEmpty { return [] }
        if let pick, pick.made == listed.timesWorkedOut, pick.selection == selection { return pick.records }
        let records = screen.listedSelection(rows)
        pick = (listed.timesWorkedOut, selection, records)
        return records
    }

    func forget() {
        all.forget()
        listed.forget()
        pick = nil
    }
}
