import PolicyWire
import XCTest
@testable import OpenConnectionKit

/// How the state of an online list reads, and what the list page does when a command changes it.
@MainActor final class SubscriptionPresentationTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func descriptor(active: Bool = true) -> SubscriptionDescriptor {
        SubscriptionDescriptor(
            id: "s1", url: "https://example.com/l.txt", kind: .blocklist, groupID: "g1", updateIntervalSeconds: 0, disableNewAllowRules: true, active: active)
    }
    private func info(
        _ phase: SubscriptionPhaseWire, active: Bool = true, rules: Int = 10, rejected: Int = 0, success: Date? = nil, next: Date? = nil, failures: Int = 0
    ) -> SubscriptionInfo {
        SubscriptionInfo(
            descriptor: descriptor(active: active), phase: phase, lastSuccess: success, ruleCount: rules, rejectedLineCount: rejected, nextDue: next,
            consecutiveFailures: failures)
    }

    func testTheBadgeIsRedWhenFailingGreenWhenUpToDateAndQuietOtherwise() {
        XCTAssertEqual(SubscriptionPresentation.tone(info(.failing)), .failing)
        XCTAssertEqual(SubscriptionPresentation.tone(info(.upToDate)), .healthy)
        XCTAssertEqual(SubscriptionPresentation.tone(info(.neverUpdated)), .quiet)
        XCTAssertEqual(SubscriptionPresentation.tone(info(.disabled)), .quiet)
    }
    func testThePhaseReadsInWords() {
        XCTAssertEqual(SubscriptionText.phase(info(.neverUpdated)), "Not updated yet")
        XCTAssertEqual(SubscriptionText.phase(info(.upToDate)), "Up to date")
        XCTAssertEqual(SubscriptionText.phase(info(.failing, failures: 3)), "Failing (3 in a row)")
        XCTAssertEqual(SubscriptionText.phase(info(.disabled)), "Inactive")
    }
    func testTheFactsOfACard() throws {
        try useShippedCatalogue()
        XCTAssertEqual(SubscriptionPresentation.rulesText(info(.upToDate, rules: 120)), "120")
        XCTAssertEqual(SubscriptionPresentation.rulesText(info(.upToDate, rules: 120, rejected: 1)), "120, 1 line rejected")
        XCTAssertEqual(SubscriptionPresentation.rulesText(info(.upToDate, rules: 120, rejected: 5)), "120, 5 lines rejected")
        XCTAssertEqual(SubscriptionPresentation.lastSuccessText(info(.upToDate)), "Never")
        XCTAssertEqual(SubscriptionPresentation.lastSuccessText(info(.upToDate, success: t0)), t0.formatted(date: .abbreviated, time: .shortened))
        XCTAssertEqual(SubscriptionPresentation.nextUpdateText(info(.upToDate, active: false, next: t0)), "Not scheduled")
        XCTAssertEqual(SubscriptionPresentation.nextUpdateText(info(.upToDate)), "When you choose Update Now")
        XCTAssertEqual(SubscriptionPresentation.nextUpdateText(info(.upToDate, next: t0)), t0.formatted(date: .abbreviated, time: .shortened))
        XCTAssertEqual(SubscriptionPresentation.customIntervalText(seconds: 12 * 3600), "Every 12 hours")
        XCTAssertEqual(SubscriptionPresentation.customIntervalText(seconds: 3600), "Every 1 hour")
        XCTAssertEqual(SubscriptionPresentation.listCountText(1), "1 list from the web")
        XCTAssertEqual(SubscriptionPresentation.listCountText(0), "0 lists from the web")
    }
    func testTheStatusLineOfAGroup() throws {
        try useShippedCatalogue()
        XCTAssertEqual(SubscriptionPresentation.statusLine(info(.neverUpdated, rules: 1)), "Not updated yet · 1 rule")
        let line = SubscriptionPresentation.statusLine(info(.upToDate, rules: 4, success: Date()))
        XCTAssertTrue(line.hasPrefix("Up to date · 4 rules · updated "), line)
    }
    func testTheRuleCountsOfTheParserAreSortedAndNamed() {
        let i = SubscriptionInfo(descriptor: descriptor(), phase: .upToDate, parseCounts: ["unsupportedRules": 2, "cosmeticRulesIgnored": 120, "weirdKind": 1])
        XCTAssertEqual(SubscriptionText.parseCounts(i), ["Cosmetic rules ignored: 120", "Unsupported rules: 2", "Weird kind: 1"])
    }

    func testACommandThatWorksClearsTheMessageAndOneThatFailsLeavesItsError() async {
        let commands = SubscriptionCommands()
        await commands.run { throw StoreError.invalid("nope") }
        XCTAssertNotNil(commands.message)
        await commands.run {}
        XCTAssertNil(commands.message)
    }
    func testUpdateNowKeepsTheListBusyAndShowsWhatTheServiceAnswered() async throws {
        let commands = SubscriptionCommands()
        let list = info(.upToDate)
        var busyDuring = false
        await commands.update(list) {
            busyDuring = commands.isBusy(list)
            return SubscriptionUpdateResult(info: list, outcome: .notModified, applied: false)
        }
        XCTAssertTrue(busyDuring)
        XCTAssertFalse(commands.isBusy(list), "busy ends with the update")
        XCTAssertEqual(commands.message, "Already up to date.")
        await commands.update(list) { throw StoreError.invalid("offline") }
        XCTAssertFalse(commands.isBusy(list), "busy ends when the update fails too")
        XCTAssertTrue(commands.message?.contains("offline") == true)
        commands.clearMessage()
        XCTAssertNil(commands.message)
    }
}
