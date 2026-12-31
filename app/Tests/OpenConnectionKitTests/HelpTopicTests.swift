import Foundation
import Testing

@testable import OpenConnectionKit

/// What the info buttons say: every page has an explanation, in both languages, and short enough to be read in one go.
struct HelpTopicTests {
    private static let pages: [MainSection] = [
        .home, .activity, .apps, .destinations, .alerts, .rules, .blocklists, .subscriptions, .dns, .profiles, .status
    ]
    /// "About 90 words in all", with the headings and the words in the drawing.
    private static let mostWords = 90

    private func texts(_ explanation: Explanation) -> [String] {
        [explanation.question, explanation.answer, explanation.useTitle, explanation.use] + explanation.way.map(\.name)
    }

    @Test("every page of the main window has an explanation of its own, which says what the page does")
    func everyPageHasItsOwn() {
        let topics = Self.pages.map(HelpTopic.init(page:))
        #expect(Set(topics).count == Self.pages.count)
        for topic in topics { #expect(topic.explanation.useTitle == "What this page does", "\(topic)") }
        #expect(Set(HelpTopic.allCases.map(\.explanation.use)).count == HelpTopic.allCases.count, "no two buttons say the same")
    }

    @Test("every explanation begins with a question and answers it in whole sentences", arguments: ["en", "de"], HelpTopic.allCases)
    func beginsWithAQuestion(language: String, topic: HelpTopic) throws {
        try Catalogue.$scoped.withValue(ShippedCatalogue.cached().lookup(language: language)) {
            let explanation = topic.explanation
            #expect(explanation.question.hasSuffix("?"))
            #expect(explanation.answer.hasSuffix("."))
            #expect(explanation.use.hasSuffix("."))
            #expect(explanation.way.count != 1, "a way has two ends")
        }
    }

    @Test("an explanation is at most 90 words long in both languages", arguments: ["en", "de"], HelpTopic.allCases)
    func isShort(language: String, topic: HelpTopic) throws {
        try Catalogue.$scoped.withValue(ShippedCatalogue.cached().lookup(language: language)) {
            let words = texts(topic.explanation).joined(separator: " ").split(whereSeparator: \.isWhitespace).count
            #expect(words <= Self.mostWords, "\(topic) has \(words) words in \(language)")
        }
    }

    @Test("every text is in the catalogue and has a German one", arguments: HelpTopic.allCases)
    func isTranslated(topic: HelpTopic) throws {
        let catalogue = try ShippedCatalogue.cached()
        for text in texts(topic.explanation) { #expect(catalogue.text(text, language: "de") != nil, "\(text)") }
    }
}
