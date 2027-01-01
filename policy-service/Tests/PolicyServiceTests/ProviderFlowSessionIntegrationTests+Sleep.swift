import Foundation
import Testing

@testable import PolicyService

/// The filter keeps a connection over any sleep, and so must the history.
extension ProviderFlowSessionIntegrationTests {
    @Test("a connection still open after a week asleep keeps its row, and a hidden one stays hidden")
    func aConnectionStillOpenAfterAWeekAsleepIsCounted() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let (open, hidden) = (UUID(), UUID())
        for id in [open, hidden] {
            try await rig.admit(id)
            try await rig.report(id, sequence: 1, sent: 5, received: 5)
        }
        #expect(try await rig.hub?.hide(userID: rig.user, flowIDs: [hidden.uuidString]) == 1)
        rig.clock.advance(by: 7 * 86_400)
        for id in [open, hidden] { try await rig.report(id, sequence: 2, sent: 1_005, received: 2_005) }
        #expect(try await rig.rows().map(\.connectionID) == [open.uuidString])
        #expect(try await rig.rows().map(\.bytesIn) == [2_005])
        let history = try #require(try await rig.hub?.wholeHistory())
        #expect(history.counters(.all).bytesIn == 4_010)
        #expect(history.counters(.hidden).bytesIn == 2_005)
    }
}
