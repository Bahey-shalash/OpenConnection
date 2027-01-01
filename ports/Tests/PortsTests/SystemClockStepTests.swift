import Foundation
import Testing

@testable import Clocks

struct SystemClockStepTests {
    @Test(
        "no timer of a wall-time sleep may end later than the deadline and its tolerance",
        arguments: [30.0, 600, 601, 630, 659, 3_600, 86_400])
    func noTimerOvershoots(remaining: TimeInterval) {
        let next = SystemClock.step(remaining: remaining, tolerance: 1, longest: 600)
        #expect(next.wait <= 600)
        #expect(next.wait + next.tolerance <= remaining + 1)
    }
}
