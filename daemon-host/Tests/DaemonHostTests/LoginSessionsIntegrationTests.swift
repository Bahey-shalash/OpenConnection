import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import DaemonHost

struct LoginSessionsIntegrationTests {
    /// The dynamic store of this machine, read only.
    @Test("the logins are reported before start returns, and it can be stopped and started again", .tags(.integration))
    func theLoginsAreReported() {
        let system = SystemLoginSessions()
        let reports = LockedBox(0)
        for count in 1...2 {
            system.start { _ in reports.value += 1 }
            #expect(reports.value >= count)
            system.cancel()
        }
    }
}

extension DaemonRuntimeIntegrationTests {
    @Test("the Mac leaves the Focus of a person who logs out, and a stop ends the watch", .timeLimit(.minutes(1)))
    func theFocusOfAPersonWhoLogsOut() async throws {
        let h = try await host(profiles: [Profile(id: "work", name: "Work")])
        let agent = try connect(h)
        defer { agent.invalidate() }
        let change = try WireCoding.encoder.encode(FocusChange(FocusChoice(profileID: "work"), at: h.clock.now.timeIntervalSince1970))
        _ = try await agentCall(FocusStatus.self, agent) { $0.setFocus?(payload: change, withReply: $1) }
        #expect(await h.runtime.configuration.activeProfileState().profileID == "work", "macOS has not said who is there")
        h.logins.emit([])
        while await h.runtime.configuration.activeProfileState().profileID != nil { await Task.yield() }
        h.logins.emit([geteuid()])
        while await h.runtime.configuration.activeProfileState().profileID != "work" { await Task.yield() }
        try await h.runtime.stop()
        #expect(!h.logins.isFollowed)
    }
}
