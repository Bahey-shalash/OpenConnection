import PolicyWire
import Testing

@testable import OpenConnectionKit

/// The words for the phase of an online list and for what the parser counted.
@MainActor struct SubscriptionTextTests {
    @Test("the phase reads in words")
    func phaseReadsInWords() {
        #expect(SubscriptionText.phase(SubscriptionPresentationFakes.info(.neverUpdated)) == "Not updated yet")
        #expect(SubscriptionText.phase(SubscriptionPresentationFakes.info(.upToDate)) == "Up to date")
        #expect(SubscriptionText.phase(SubscriptionPresentationFakes.info(.failing, failures: 3)) == "Failing (3 in a row)")
        #expect(SubscriptionText.phase(SubscriptionPresentationFakes.info(.disabled)) == "Inactive")
    }

    @Test("the rule counts of the parser are sorted and named")
    func ruleCountsOfTheParserAreSortedAndNamed() {
        let i = SubscriptionInfo(
            descriptor: SubscriptionPresentationFakes.descriptor(), phase: .upToDate,
            parseCounts: ["unsupportedRules": 2, "cosmeticRulesIgnored": 120, "weirdKind": 1])
        #expect(SubscriptionText.parseCounts(i) == ["Cosmetic rules ignored: 120", "Unsupported rules: 2", "Weird kind: 1"])
    }

    @Test("every count the service sends has its own wording")
    func everyCountTheServiceSendsHasItsOwnWording() {
        let info = SubscriptionInfo(
            descriptor: SubscriptionPresentationFakes.descriptor(), phase: .upToDate,
            parseCounts: ["exceptions": 3, "removedByExceptions": 2, "unrepresentableExceptions": 1, "wholeSpaceRefused": 4])
        #expect(
            SubscriptionText.parseCounts(info) == [
                "Exception lines: 3", "Names left out by exceptions: 2", "Exceptions that could not be applied: 1",
                "Addresses too wide to block: 4"
            ])
    }

    @Test("the names left out because they are too broad are given with their number", arguments: [(2, ")"), (7, ", …)")])
    func theNamesLeftOutAreGiven(count: Int, end: String) {
        let info = SubscriptionInfo(
            descriptor: SubscriptionPresentationFakes.descriptor(), phase: .upToDate, parseCounts: ["publicSuffixes": count],
            publicSuffixExamples: ["co.uk", "com.au"])
        #expect(SubscriptionText.parseCounts(info) == ["Too broad to block: \(count) (co.uk, com.au" + end])
    }
}
