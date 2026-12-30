import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// `ProviderRPC.nextDNSState` over the real boundary: the DNS proxy's open call for the next state.
extension ProviderEndpointIntegrationTests {
    /// Pins R-30: the proxy asked every two seconds, and learned of a change up to that much later.
    @Test("the open call is answered by each change the proxy follows, and ends with a shutdown", .timeLimit(.minutes(1)))
    func nextStateWaitsForAChange() async throws {
        let dns = DNSTelemetryHub()
        let h = try await ServiceHarness.make(profiles: [Profile(id: "work", name: "Work")], admins: [geteuid()], dns: dns)
        defer { Task { await h.shutdown() } }
        await h.coordinator.setActiveProfileProvider(h.configuration)
        let first = h.connectProvider()
        func decode(_ data: Data) throws -> ActiveDNSProfileReply { try WireCoding.decoder.decode(ActiveDNSProfileReply.self, from: data) }
        var state = try decode(try await h.providerCall(first) { $0.activeDNSProfile(withReply: $1) })
        #expect(state.profileID == nil)

        let actor = ConfigurationActor(userID: geteuid(), isAdministrator: true, origin: .direct)
        let deny = Rule(id: "t", action: .deny, destination: Destination(.domain, "tracker.example"))
        let changes: [(String, () async throws -> Void)] = [
            ("another profile", { _ = try await h.configuration.setActiveProfile("work", as: actor) }),
            (
                "another rule",
                {
                    _ = try await h.configuration.apply(
                        ConfigurationChange(expectedRevision: await h.configuration.revisions().revision, operations: [.upsertRule(deny)]), as: actor)
                }
            ),
            ("somebody looks", { _ = await dns.freshMetrics() })
        ]
        for (what, change) in changes {
            let known = try #require(state.stateID)
            let proxy = h.connectProvider()
            let open = Task { try await h.providerCall(proxy) { $0.nextDNSState(stateID: known, withReply: $1) } }
            while !dns.isFollowed, !Task.isCancelled { await Task.yield() }
            try await change()
            state = try decode(try await open.value)
            #expect(state.stateID != known, "\(what)")
        }
        #expect(state.profileID == "work")

        let last = try #require(state.stateID)
        let proxy = h.connectProvider()
        let left = Task { try await h.providerCall(proxy) { $0.nextDNSState(stateID: last, withReply: $1) } }
        await h.shutdown()
        await #expect(throws: (any Error).self) { _ = try await left.value }
    }
}
