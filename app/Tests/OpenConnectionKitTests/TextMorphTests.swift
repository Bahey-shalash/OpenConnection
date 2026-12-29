import Testing

@testable import OpenConnectionKit

/// Which letters stay when a word turns into another.
struct TextMorphTests {
    private func keptLetters(_ old: String, _ new: String) -> String {
        let morph = TextMorph(from: old, to: new)
        return String(morph.kept.map { morph.new[$0.to] })
    }

    @Test("the letters both words have stay, the others arrive between them")
    func sharedLettersStay() {
        let morph = TextMorph(from: "SPD", to: "SPEED")
        #expect(morph.kept == [.init(from: 0, to: 0), .init(from: 1, to: 1), .init(from: 2, to: 4)])
        #expect(morph.leaving == [])
        #expect(morph.arriving == [2, 3])
    }

    @Test(
        "words that name the two sides of a state keep what they share",
        arguments: [
            ("Allow", "Allowed", "Allow"), ("Block Everything", "Unblock Everything", "lock Everything"), ("Turn On…", "Turn Off…", "Turn O…"),
            ("Pause", "Paused", "Pause"), ("Verbinden", "Verbinden", "Verbinden")
        ])
    func wordsKeepWhatTheyShare(old: String, new: String, kept: String) { #expect(keptLetters(old, new) == kept) }

    @Test("a kept letter is the same in both words, and the order never crosses")
    func keptLettersAreTheSameAndInOrder() {
        let morph = TextMorph(from: "3 apps are online", to: "12 apps want to connect")
        #expect(morph.kept.allSatisfy { morph.old[$0.from] == morph.new[$0.to] })
        #expect(zip(morph.kept, morph.kept.dropFirst()).allSatisfy { $0.from < $1.from && $0.to < $1.to })
        #expect(morph.kept.count + morph.leaving.count == morph.old.count)
        #expect(morph.kept.count + morph.arriving.count == morph.new.count)
    }

    @Test("words without much in common change as a whole", arguments: [("Home", "Quit"), ("", "Allow"), ("Allow", "")])
    func wordsWithoutMuchInCommonChangeAsAWhole(old: String, new: String) { #expect(TextMorph(from: old, to: new).kept.isEmpty) }

    @Test("a long sentence only fades")
    func longSentenceOnlyFades() {
        let sentence = String(repeating: "a", count: TextMorph.longest + 1)
        #expect(TextMorph(from: sentence, to: sentence).kept.isEmpty)
    }
}
