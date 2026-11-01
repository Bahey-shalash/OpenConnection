import PortsTestSupport
import TrafficStats
import PolicyCore
import PolicyService
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

/// The source that sends simulated alerts to the local simulation and real ones to the service.
@MainActor struct RoutingPromptSourceTests {
    @Test("simulated answers stay local and real ones go to the service")
    func simulatedAnswersStayLocalAndRealOnesGoToTheService() async throws {
        let router = RoutingPromptSource()
        let service = FakeSource([sampleRequest(host: "svc.example.com")])
        router.setService(service)
        let local = sampleRequest(host: "sim.example.com")
        await router.simulated.enqueue(local)
        let all = try await router.fetchRequests()
        #expect(all.count == 2)
        try await router.respond(to: local, action: .deny)
        let a1 = await router.simulated.answered.count
        let a2 = await service.answers.count
        #expect(a1 == 1)
        #expect(a2 == 0)
        try await router.respond(to: all[0], action: .allow)
        let a3 = await service.answers.count
        #expect(a3 == 1)
        router.setService(nil)
        await #expect(throws: (any Error).self, "with no service an answer fails") { try await router.respond(to: sampleRequest(), action: .allow) }
    }
}
