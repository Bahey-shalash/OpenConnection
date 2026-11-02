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
}
