import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// A question that takes the place of another has its buttons under the pointer: for half a second a click does nothing.
extension AlertCoordinatorTests {
    @Test("a click answers nothing for half a second after a question came to the front, also the second half of a double-click")
    func clickAnswersNothingJustAfterAQuestionCameToTheFront() async throws {
        let clock = ManualClock()
        let first = sampleRequest()
        let second = sampleRequest(host: "other.example.org")
        let (c, source, _, _, _) = await coordinatorWithNotifier([first, second], clock: clock)
        c.queue.choice.lifetime = .once
        #expect(c.isSettling)
        await c.click(.allow, on: first)
        #expect(await source.answers.isEmpty)
        await clock.waitForSleepers(1)
        clock.advance(by: 0.5)
        await until("the buttons to answer") { !c.isSettling }
        await c.click(.allow, on: first)
        #expect(await source.answers.count == 1)
        // The second click of a double-click lands on the next question.
        #expect(c.isSettling)
        await c.click(.allow, on: second)
        #expect(await source.answers.count == 1)
        #expect(c.queue.current?.id == second.id)
        await clock.waitForSleepers(1)
        clock.advance(by: 0.5)
        await until("the buttons to answer") { !c.isSettling }
        // A click on the card of the question before, which is still fading out, is not one for this question.
        await c.click(.deny, on: first)
        #expect(await source.answers.count == 1)
        await c.click(.deny, on: second)
        #expect(await source.answers.count == 2)
        #expect(!c.isSettling, "nothing waits any more")
    }
}
