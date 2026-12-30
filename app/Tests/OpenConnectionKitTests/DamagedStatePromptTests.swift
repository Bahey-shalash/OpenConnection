import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// F-02, owner addition: the launch question about a damaged saved filter state is asked only while the filter reports it pending and the
/// owner has not answered. An answer stops it.
struct DamagedStatePromptTests {
    private func status(pending: Bool?) -> FilterVerificationStatus {
        var totals = FilterAvailabilityTotals(failMode: .allow)
        totals.savedStatePending = pending
        return FilterVerificationStatus(enabled: true, reportsChecked: 0, mismatchCount: 0, recent: [], availability: totals)
    }

    @Test("a damaged state with no answer is pending, and an answer, or no report of it, is not")
    func pendingOnlyWhileUnanswered() {
        var unanswered = AppSettings()
        unanswered.general.filterDamagedStateDefault = nil
        #expect(DamagedStatePrompt.isPending(settings: unanswered, filter: status(pending: true)))
        #expect(!DamagedStatePrompt.isPending(settings: unanswered, filter: status(pending: nil)))
        #expect(!DamagedStatePrompt.isPending(settings: unanswered, filter: nil))

        var answered = unanswered
        answered.general.filterDamagedStateDefault = .block
        #expect(!DamagedStatePrompt.isPending(settings: answered, filter: status(pending: true)), "answered once, not asked again")
    }
}
