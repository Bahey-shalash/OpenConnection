import Testing
@testable import OpenConnectionKit

/// The row of the monitor's list.
@MainActor struct MonitorRowTests {
    @Test("the outcome of a row is uniform or mixed")
    func outcomeOfARowIsUniformOrMixed() {
        var r = MonitorFakes.row()
        #expect(r.uniformOutcome == nil)
        r.allowed = 2
        #expect(r.uniformOutcome == true)
        r.denied = 1
        #expect(r.uniformOutcome == nil)
        r.allowed = 0
        #expect(r.uniformOutcome == false)
    }

    /// VoiceOver read the row piece by piece: the traffic twice, and "Expand, button" between the name and the numbers.
    @Test("VoiceOver hears the outcome, the connections and the traffic of a row, each once")
    func spokenFactsNameEachThingOnce() {
        var r = MonitorFakes.row()
        #expect(r.spokenFacts(outcome: nil, isOnMap: false, bits: false) == tr("Mixed outcomes"))
        r.connections = 3
        r.sent = 2_000
        r.received = 5_000
        let traffic = tr("Sent %@, received %@", ByteFormat.string(2_000, bits: false), ByteFormat.string(5_000, bits: false))
        let facts = r.spokenFacts(outcome: true, isOnMap: true, bits: false)
        #expect(facts == [tr("Allowed"), tr("%lld connections", count: 3), traffic, tr("Shown on the map")].joined(separator: ", "))
        #expect(r.spokenFacts(outcome: false, isOnMap: false, bits: false).hasPrefix(tr("Blocked") + ", "))
    }
}
