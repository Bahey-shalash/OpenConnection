import Foundation
import Testing

@testable import SubscriptionUpdater

/// The phase a list shows, from its configuration and its state.
struct SubscriptionStatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var failing: SubscriptionState {
        var state = SubscriptionState()
        state.etag = "\"old\""
        state.lastModified = "yesterday"
        state.ruleCount = 7
        state.lastSuccess = now.addingTimeInterval(-10_000)
        state.consecutiveFailures = 2
        state.lastError = "HTTP status 500"
        return state
    }

    @Test("the phase follows from the configuration and the state")
    func phaseFollowsFromTheConfigurationAndTheState() {
        var config = SubscriptionConfig(id: "a", url: "https://lists.example.com/a.txt", kind: .blocklist, groupID: "g")
        #expect(SubscriptionStatus(config, SubscriptionState()).phase == .neverUpdated)
        #expect(SubscriptionStatus(config, failing).phase == .failing)
        #expect(SubscriptionStatus(config, failing.recordingNotModified(at: now, nextDue: nil)).phase == .upToDate)
        config.active = false
        #expect(SubscriptionStatus(config, failing).phase == .disabled, "disabled wins over failing")
    }
}
