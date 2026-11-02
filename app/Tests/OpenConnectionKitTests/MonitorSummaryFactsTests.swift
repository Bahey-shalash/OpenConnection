import Testing
@testable import OpenConnectionKit

/// What the monitor's summary works out from the records on screen.
@Suite(.publicSuffixList)
@MainActor struct MonitorSummaryFactsTests {
    private func c(
        _ id: String, process: String = "/usr/bin/curl", outcome: MonitorOutcome = .allowed, direction: MonitorConnection.Direction? = .outgoing
    ) -> MonitorConnection {
        MonitorFakes.connection(id, process: process, outcome: outcome, direction: direction)
    }

    @Test("the summary counts processes, unconfirmed and incoming")
    func summaryCountsProcessesUnconfirmedAndIncoming() {
        let facts = MonitorSummaryFacts(records: [
            c("1"), c("2", process: "/usr/bin/ssh", outcome: .unknown), c("3", process: "/usr/bin/ssh", outcome: .unknown, direction: .incoming),
            c("4", process: "/bin/a"), c("5", process: "/bin/b")
        ])
        #expect(facts.processes == 4)
        #expect(facts.unconfirmed == 2)
        #expect(facts.incoming == 1)
        #expect(facts.topProcesses.count == 3, "the top lists stop at three")
        #expect(facts.domains == 1)
        #expect(facts.topDomains.count == 1)
    }
}
