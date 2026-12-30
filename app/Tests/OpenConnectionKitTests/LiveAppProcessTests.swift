import Foundation
import Testing

@testable import OpenConnectionKit

/// What the real process says about itself. Only the questions are asked here: nothing is started and nothing quits.
@MainActor struct LiveAppProcessTests {
    @Test("it reads its own footprint and knows which processes run")
    func itReadsItsOwnFootprint() {
        let process = LiveAppProcess()
        #expect(process.identifier == getpid())
        #expect(process.footprint > 1 << 20)
        #expect(process.isRunning(process.identifier))
        #expect(process.isRunning(1), "a process of another user counts too")
        #expect(!process.isRunning(.max))
        #expect(process.secondsSinceInput >= 0)
    }
}
