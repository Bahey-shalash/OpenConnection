import PortsTestSupport
import TrafficStats
import PolicyCore
import PolicyService
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

/// The questions come from the service of the moment, and there are none without one.
@MainActor struct ServicePromptSourceTests {
    @Test("questions and answers go to the service that is connected now")
    func questionsAndAnswersGoToTheServiceOfTheMoment() async throws {
        let source = ServicePromptSource()
        #expect(try await source.fetchRequests().isEmpty)
        await #expect(throws: (any Error).self, "with no service an answer fails") { try await source.respond(to: sampleRequest(), action: .allow) }
        let first = FakeSource([sampleRequest(host: "one.example.com")])
        source.setService(first)
        let request = try #require(try await source.fetchRequests().first)
        try await source.respond(to: request, action: .allow)
        #expect(await first.answers.map(\.0) == [request.id])
        source.setService(FakeSource([sampleRequest(host: "two.example.com")]))
        #expect(try await source.fetchRequests().map(\.bestName) == ["two.example.com"])
        source.setService(nil)
        #expect(try await source.fetchRequests().isEmpty)
    }
}
