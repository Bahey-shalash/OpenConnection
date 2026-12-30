import Testing

@testable import OpenConnectionKit

/// What the old copy of the app starts the new one with.
struct RenewalArgumentTests {
    @Test("the new copy reads which process it takes over from")
    func theNewCopyReadsWhichProcessItTakesOverFrom() {
        #expect(RenewalArgument.predecessor(in: ["/app"] + RenewalArgument.arguments(from: 4711)) == 4711)
    }

    @Test(
        "anything else is an ordinary start",
        arguments: [["/app"], ["/app", "--take-over-from"], ["/app", "--take-over-from", "x"], ["/app", "--take-over-from", "0"], ["--take-over-from", "-1"]])
    func anythingElseIsAnOrdinaryStart(arguments: [String]) {
        #expect(RenewalArgument.predecessor(in: arguments) == nil)
    }

    @Test("the app's own switches go along, a request to do something once does not")
    func theAppsOwnSwitchesGoAlong() {
        let passed = RenewalArgument.environment(
            from: DevelopmentSwitches([
                "OPENCONNECTION_STATE_DIR": "/state", "OPENCONNECTION_ACTIVATE": "dnsProxy", "OPENCONNECTION_OPEN_WINDOWS": "monitor", "HOME": "/Users/x"
            ]))
        #expect(passed == ["OPENCONNECTION_STATE_DIR": "/state"])
    }
}
