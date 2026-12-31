import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// How the state of an online list reads on its card and in the group's status line.
@MainActor struct SubscriptionPresentationTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func info(
        _ phase: SubscriptionPhaseWire, active: Bool = true, rules: Int = 10, rejected: Int = 0, success: Date? = nil, next: Date? = nil, failures: Int = 0
    ) -> SubscriptionInfo {
        SubscriptionPresentationFakes.info(phase, active: active, rules: rules, rejected: rejected, success: success, next: next, failures: failures)
    }

    @Test("the badge is red when failing, green when up to date and quiet otherwise")
    func badgeIsRedWhenFailingGreenWhenUpToDateAndQuietOtherwise() {
        #expect(SubscriptionPresentation.tone(info(.failing)) == .failing)
        #expect(SubscriptionPresentation.tone(info(.upToDate)) == .healthy)
        #expect(SubscriptionPresentation.tone(info(.neverUpdated)) == .quiet)
        #expect(SubscriptionPresentation.tone(info(.disabled)) == .quiet)
    }

    @Test("the facts of a card read in words", .shippedCatalogue())
    func factsOfACardReadInWords() {
        #expect(SubscriptionPresentation.rulesText(info(.upToDate, rules: 120)) == "120")
        #expect(SubscriptionPresentation.rulesText(info(.upToDate, rules: 120, rejected: 1)) == "120, 1 line rejected")
        #expect(SubscriptionPresentation.rulesText(info(.upToDate, rules: 120, rejected: 5)) == "120, 5 lines rejected")
        #expect(SubscriptionPresentation.rulesText(info(.upToDate, rules: 85_000)) == 85_000.formatted(), "grouped, as other counts are")
        #expect(SubscriptionPresentation.lastSuccessText(info(.upToDate)) == "Never")
        #expect(SubscriptionPresentation.lastSuccessText(info(.upToDate, success: t0)) == t0.formatted(date: .abbreviated, time: .shortened))
        #expect(SubscriptionPresentation.nextUpdateText(info(.upToDate, active: false, next: t0)) == "Not scheduled")
        #expect(SubscriptionPresentation.nextUpdateText(info(.upToDate)) == "When you choose Update Now")
        #expect(SubscriptionPresentation.nextUpdateText(info(.upToDate, next: t0)) == t0.formatted(date: .abbreviated, time: .shortened))
        #expect(SubscriptionPresentation.customIntervalText(seconds: 12 * 3600) == "Every 12 hours")
        #expect(SubscriptionPresentation.customIntervalText(seconds: 3600) == "Every 1 hour")
        #expect(SubscriptionPresentation.listCountText(1) == "1 list from the web")
        #expect(SubscriptionPresentation.listCountText(0) == "0 lists from the web")
    }

    @Test("the status line of a group", .shippedCatalogue())
    func statusLineOfAGroup() {
        #expect(SubscriptionPresentation.statusLine(info(.neverUpdated, rules: 1)) == "Not updated yet · 1 rule")
        let line = SubscriptionPresentation.statusLine(info(.upToDate, rules: 4, success: Date()))
        #expect(line.hasPrefix("Up to date · 4 rules · updated "), "\(line)")
    }
}
