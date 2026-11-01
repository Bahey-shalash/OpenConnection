import Foundation
import Testing

@testable import OpenConnectionUpdater

/// The in-memory store keeps the preferences and the trust state apart, as the file does.
struct InMemoryPreferencesStoreTests {
    @Test("the preferences and the trust state are kept apart")
    func keepsThePreferencesAndTheTrustStateApart() throws {
        let newer = Date(timeIntervalSince1970: 1_800_000_000)
        let memory = InMemoryPreferencesStore()
        try memory.saveTrust(FeedTrustState(newestFeedDate: newer))
        memory.save(UpdatePreferences())
        memory.update { $0.channel = .beta }
        #expect(try memory.loadTrust().newestFeedDate == newer)
        #expect(try memory.updateOrThrow { $0.automaticChecks = false }.channel == .beta)
        #expect(!memory.load().automaticChecks)
    }
}
