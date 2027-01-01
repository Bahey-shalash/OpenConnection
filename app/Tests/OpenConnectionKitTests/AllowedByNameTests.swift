import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// A site allowed by name is recognised only through the DNS proxy, so without it the Mac must not be called protected as asked.
@MainActor struct AllowedByNameTests {
    @Test("a site allowed by name makes a missing DNS proxy be said, a blocked one does not")
    func allowedByName() async throws {
        let backend = FakeBackend()
        await backend.setVerification(
            FilterVerificationStatus(enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: true, dnsProxyConnected: false))
        let graph = AppGraph.testing(clock: ManualClock())
        await graph.store.attach(backend)
        try graph.store.repository.add(Rule(id: "deny", action: .deny, destination: Destination(.host, "ads.example.com")))
        #expect(graph.controls.protection == .protected)
        try graph.store.repository.add(Rule(id: "allow", action: .allow, destination: Destination(.domain, "example.com")))
        #expect(graph.controls.protection == .namesUnchecked)
    }
    /// Home, the panel and the octopus would say "partly protected" for a rule that could not open anything with the proxy either.
    @Test("a rule that is not in force does not ask for the DNS proxy")
    func allowedByNameElsewhere() async throws {
        let backend = FakeBackend()
        await backend.setVerification(
            FilterVerificationStatus(enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: true, dnsProxyConnected: false))
        let graph = AppGraph.testing(clock: ManualClock())
        await graph.store.attach(backend)
        let site = Destination(.domain, "example.com")
        try graph.store.repository.addProfile(Profile(id: "work", name: "Work"))
        var elsewhere = Rule(id: "work", action: .allow, destination: site)
        elsewhere.profileID = "work"
        try graph.store.repository.add(elsewhere)
        #expect(graph.controls.protection == .protected)
        try graph.store.repository.add(Rule(id: "here", action: .allow, destination: site))
        #expect(graph.controls.protection == .namesUnchecked)
    }
}

/// Try Your Rules must not promise what the DNS proxy's absence takes away.
@MainActor struct TriedAllowedByNameTests {
    @Test("trying a site allowed by name says that the rule does not apply without the DNS proxy", arguments: [false, true])
    func tried(connected: Bool) async throws {
        let backend = FakeBackend()
        await backend.setVerification(
            FilterVerificationStatus(enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: true, dnsProxyConnected: connected))
        let graph = AppGraph.testing(clock: ManualClock())
        await graph.store.attach(backend)
        try graph.store.repository.add(Rule(id: "allow", action: .allow, destination: Destination(.host, "example.com")))
        #expect((graph.store.mirror.unheardName("allow") != nil) == !connected)
    }
}
