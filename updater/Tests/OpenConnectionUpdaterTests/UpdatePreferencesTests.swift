import Foundation
import Testing

@testable import OpenConnectionUpdater

/// When a background check is due.
struct UpdatePreferencesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_100)

    @Test("a failed check retries sooner")
    func failedCheckRetriesSooner() {
        var p = UpdatePreferences()
        p.lastCheck = now
        p.lastCheckFailed = true
        #expect(!p.isCheckDue(now: now.addingTimeInterval(600)))
        #expect(p.isCheckDue(now: now.addingTimeInterval(3601)))
        p.lastCheckFailed = false
        #expect(!p.isCheckDue(now: now.addingTimeInterval(3601)))
        p.automaticChecks = false
        #expect(!p.isCheckDue(now: now.addingTimeInterval(1e9)))
    }
}
