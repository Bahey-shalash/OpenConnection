import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Only a person lets a connection through: what happens to a question whose Allow a program pressed.
extension AlertCoordinatorTests {
    @Test("an Allow that a program pressed leaves the question, says why, and is said again each time")
    func aProgramsAllowIsRefused() async throws {
        let clock = ManualClock()
        let request = sampleRequest()
        let (c, source, store, _, _) = await coordinatorWithNotifier([request], clock: clock)
        var said: [String] = []
        c.context.announce = { said.append($0) }
        clock.advance(by: 1)
        await c.click(.allow, on: request, by: .withoutInput())
        #expect(await source.answers.isEmpty)
        #expect(c.queue.current?.id == request.id)
        #expect(store.rules.isEmpty)
        let problem = try #require(c.problem)
        #expect(said.isEmpty, "the line on screen speaks for itself when it shows up")
        await c.keyboardConfirm(.allow, by: .made(by: .program))
        #expect(await source.answers.isEmpty)
        #expect(said == [problem], "the same line does not")
        await c.click(.allow, on: request, by: .person)
        #expect(await source.answers.map(\.1) == [.allow])
        #expect(c.problem == nil)
    }

    @Test("a program may press Block, and Allow once the owner lets it")
    func aProgramMayBlock() async throws {
        let clock = ManualClock()
        let requests = [sampleRequest(), sampleRequest(host: "two.example.org"), sampleRequest(host: "three.example.org")]
        let (c, source, _, _, _) = await coordinatorWithNotifier(requests, clock: clock)
        clock.advance(by: 1)
        await c.click(.deny, on: requests[0], by: .made(by: .program))
        clock.advance(by: 1)
        await c.keyboardConfirm(.deny, by: .withoutInput())
        clock.advance(by: 1)
        #expect(await source.answers.map(\.1) == [.deny, .deny])
        c.context.programsMayAnswer = { true }
        await c.click(.allow, on: requests[2], by: .withoutInput())
        #expect(await source.answers.map(\.1) == [.deny, .deny, .allow])
    }

    @Test("one click lets one thing through")
    func oneClickLetsOneThingThrough() async throws {
        let clock = ManualClock()
        let requests = [sampleRequest(), sampleRequest(host: "two.example.org")]
        let (c, source, _, _, _) = await coordinatorWithNotifier(requests, clock: clock)
        let press = AnswerPress.person
        for request in requests {
            clock.advance(by: 1)
            await c.click(.allow, on: request, by: press)
        }
        #expect(await source.answers.count == 1)
        #expect(c.problem != nil)
        #expect(c.refusal(of: press) != nil, "nor does it turn a Block into an Allow afterwards")
    }

    @Test("a program cannot switch the check of an app's signature off")
    func aProgramCannotSwitchTheIdentityCheckOff() async {
        let (c, _, _, _, _) = await coordinatorWithNotifier([sampleRequest()], clock: ManualClock())
        let before = c.status
        c.disableIdentityCheck(by: .made(by: .program))
        #expect(c.status == before)
        #expect(c.problem != nil)
        c.disableIdentityCheck(by: .person)
        #expect(c.status != before)
    }
}
