import PolicyWire
import Testing
@testable import OpenConnectionKit

/// The demonstration source offers what every traffic source has, and refuses the calls only the service answers.
struct DemoTrafficSourceTests {
    @Test("the destination list is a source call and sources without it refuse")
    func destinationListIsASourceCallAndSourcesWithoutItRefuse() async {
        let source: any TrafficSource = DemoTrafficSource()
        await #expect(throws: StoreError.self, "a source without the list answered") {
            _ = try await source.destinations(TrafficDestinationsQuery())
        }
    }
}
