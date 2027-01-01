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

/// The reasons of the service why a list could not be updated, in the person's language.
@MainActor struct ListFailureTextTests {
    /// What `FetchError` says for each way a download can fail, with a 7 for every value.
    private func serviceSentences() throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("subscription-updater/Sources/SubscriptionUpdater/Model.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "public var errorDescription"))
        let end = try #require(source.range(of: "private static func meaning", range: start.upperBound..<source.endIndex))
        return source[start.upperBound..<end.lowerBound].matches(of: /return "([^"]+)"/).map {
            String($0.output.1).replacing(/\\\(Self\.[^()]*\([^()]*\)\)/, with: "").replacing(/\\\([^()]*\)/, with: "7")
        }
    }

    @Test("every reason the service can give is there in German", .shippedCatalogue("de"))
    func everyReasonIsTranslated() throws {
        let sentences = try serviceSentences().filter { $0 != "Cancelled" }
        #expect(sentences.count >= 10)
        for sentence in sentences { #expect(ListFailureText.shown(sentence) != sentence, "no German for: \(sentence)") }
    }

    @Test(
        "the values of a reason stay in it", .shippedCatalogue("de"),
        arguments: [
            (
                "The server answered with HTTP status 404 (there is no list at this address)",
                "Der Server hat mit HTTP-Status 404 geantwortet (unter dieser Adresse gibt es keine Liste)"
            ),
            ("The server answered with HTTP status 418", "Der Server hat mit HTTP-Status 418 geantwortet"),
            ("The download was cut off: 12 of 340 bytes arrived", "Der Download brach ab: 12 von 340 Bytes sind angekommen"),
            ("This Mac was not connected to the internet (URLError -1009)", "Dieser Mac war nicht mit dem Internet verbunden (URLError -1009)")
        ])
    func valuesStay(reason: String, german: String) {
        #expect(ListFailureText.shown(reason) == german)
        var info = SubscriptionPresentationFakes.info(.failing)
        info.lastError = reason
        #expect(info.shownError == german)
    }

    @Test("a reason the table does not know is shown as it came")
    func unknownReasonsStay() {
        #expect(ListFailureText.shown("something new") == "something new")
        #expect(ListFailureText.shown("The download exceeds") == "The download exceeds")
    }
}
