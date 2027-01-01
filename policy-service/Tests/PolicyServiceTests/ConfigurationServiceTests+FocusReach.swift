import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// A program is held against what a profile change does for every person, not for the profile of the Mac alone. Pins invariants.md X26.
extension ConfigurationServiceTests {
    private var profiles: Configuration {
        Configuration(
            policy: Policy(rules: []),
            profiles: [
                Profile(id: "ask", name: "Ask"), Profile(id: "open", name: "Open", mode: .silentAllow), Profile(id: "shut", name: "Shut", mode: .silentDeny)
            ])
    }
    /// Two people whose Focus brings a profile each; the Mac follows the one that changed last.
    private func focused(first: String?, last: String?) async throws -> Fixture {
        let f = try await fixture(profiles)
        try await turnOn(f, #""allowTerminalAccess":true,"programAccess":["changeRules","changeSettings"],"programAccessUntil":4000000000"#)
        for (user, profile, time) in [(502, first, 10.0), (501, last, 20.0)] {
            let person = ConfigurationActor(userID: UInt32(user), isAdministrator: false)
            _ = try await f.service.setFocus(FocusChange(FocusChoice(profileID: profile), at: time), as: person)
        }
        return f
    }
    private func change(_ operation: ConfigurationOperation, on f: Fixture, as actor: ConfigurationActor) async -> ServiceError? {
        await error {
            _ = try await f.service.apply(ConfigurationChange(expectedRevision: await f.service.revisions().revision, operations: [operation]), as: actor)
        }
    }

    @Test("a Focus ends for macOS's own services when its person logs out, and is there again with the next login")
    func aFocusOfSomeoneLoggedOut() async throws {
        let f = try await fixture(profiles)
        let choices = [FocusChoice(profileID: "shut"), FocusChoice(holdsQuestions: true)]
        /// The answer for a new connection of `user`; nil is a question.
        func answer(_ user: UInt32) async throws -> Action? {
            var flow = flow(UUID().uuidString)
            flow.userID = user
            let agent = AgentPrincipal(userID: user, sessionID: principal.sessionID)
            guard case .decided(let decision) = try await f.coordinator.evaluate(flow, principal: agent) else { return nil }
            return decision.action
        }
        for (time, choice) in choices.enumerated() {
            _ = try await f.service.setFocus(FocusChange(choice, at: TimeInterval(time + 1)), as: administrator())
            await f.service.loginsChanged([me, 502])
            #expect(try await answer(0) == .deny, "\(choice)")
            await f.service.loginsChanged([502])
            #expect(try await answer(0) == nil, "nobody is there who could see what it holds or blocks: \(choice)")
            #expect(try await answer(me) == .deny, "what still runs for that person follows it as before: \(choice)")
            await f.service.loginsChanged([me])
            #expect(try await answer(0) == .deny, "\(choice)")
        }
    }

    @Test("a program cannot make the open profile of one person's Focus the profile of everybody")
    func anOpenFocusIsNotSpread() async throws {
        let f = try await focused(first: nil, last: "open")
        let program = administrator(.terminal)
        #expect(await error { _ = try await f.service.setActiveProfile("open", as: program) } == .unauthorized)
        #expect(await change(.setActiveProfile("open"), on: f, as: program) == .unauthorized)
        #expect(await f.service.activeProfileState(for: 502).profileID == nil, "the other person is still asked")
        #expect(await error { _ = try await f.service.setActiveProfile("ask", as: program) } == nil, "nobody gets more than before")
        #expect(await error { _ = try await f.service.releaseActiveProfile(as: program) } == .unauthorized, "that would open it for the Focus again")
        #expect(await error { _ = try await f.service.setActiveProfile("open", as: administrator()) } == nil, "the app may")
        #expect(await f.service.activeProfileState(for: 502).profileID == "open")
    }

    @Test("a program cannot loosen the profile that only another person's Focus brings")
    func aStrictFocusOfAnotherPersonHolds() async throws {
        let f = try await focused(first: "shut", last: "ask")
        let program = administrator(.terminal)
        #expect(await change(.upsertProfile(Profile(id: "shut", name: "Shut")), on: f, as: program) == .unauthorized)
        #expect(await change(.deleteProfile(id: "shut"), on: f, as: program) == .unauthorized)
        #expect(await change(.setActiveProfile("ask"), on: f, as: program) == .unauthorized)
        #expect(await f.service.activeProfileState(for: 502).profileID == "shut")
        #expect(await change(.upsertProfile(Profile(id: "shut", name: "Quiet", mode: .silentDeny)), on: f, as: program) == nil, "a name opens nothing")
        #expect(await change(.setActiveProfile("shut"), on: f, as: program) == nil, "stricter for the rest, the same for this person")
        #expect(await change(.deleteProfile(id: "shut"), on: f, as: administrator()) == nil, "the app may")
    }
}
