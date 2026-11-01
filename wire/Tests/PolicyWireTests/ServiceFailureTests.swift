import Foundation
import PolicyWire
import Testing

/// The refusals a client acts on are typed; their wire text is unchanged, `invalid:<code>` (CC-MDL-05).
struct ServiceFailureTests {
    @Test("the failures keep their codes, and the statistics ones are told apart")
    func failuresKeepTheirCodes() {
        #expect(
            ServiceFailure.allCases.map(\.rawValue) == ["process-running", "identity-change-pending", "statistics-rollback-detected", "statistics-unavailable"])
        #expect(ServiceFailure.allCases.filter(\.isStatistics) == [.statisticsRollbackDetected, .statisticsUnavailable])
    }

    @Test("a failure travels as invalid:<code> and comes back as the same failure", arguments: ServiceFailure.allCases)
    func failureRoundTripsThroughItsWireText(failure: ServiceFailure) {
        let reply = ServiceReplyError.refused(failure)
        #expect(reply.wire == "invalid:" + failure.rawValue)
        #expect(ServiceReplyError(wire: reply.wire) == reply)
        #expect(ServiceReplyError(wire: reply.wire).failure == failure)
    }

    @Test("a reply that is not exactly a failure code carries no failure")
    func replyThatIsNotACodeCarriesNoFailure() {
        #expect(ServiceReplyError.invalid("Malformed request").failure == nil)
        #expect(ServiceReplyError.invalid("process-running, and more").failure == nil, "a code is matched exactly, never as a substring")
        #expect(ServiceReplyError.unauthorized.failure == nil)
    }
}
