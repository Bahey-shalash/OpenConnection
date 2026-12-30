import PolicyCore
import TrafficStats
@testable import OpenConnectionKit
import Foundation
import Testing

/// The texts of the notes the policy core attaches to a decision, and their catalogue entries.
@MainActor struct DecisionLimitationTextTests {
    private var coreSources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("policy-core/Sources/PolicyCore", isDirectory: true)
    }

    /// The text of every string literal inside each `limitations.append(...)` call, the pieces of a `+` joined in one.
    private func limitationNotes(in file: String) throws -> [String] {
        let text = try String(contentsOf: coreSources.appendingPathComponent(file), encoding: .utf8)
        var notes: [String] = []
        var rest = text[...]
        while let call = rest.range(of: "limitations.append(") {
            rest = rest[call.upperBound...]
            var depth = 1
            var inString = false
            var literal = ""
            var literals: [String] = []
            var index = rest.startIndex
            while index < rest.endIndex, depth > 0 {
                let c = rest[index]
                if inString {
                    if c == "\"" {
                        inString = false
                        literals.append(literal)
                        literal = ""
                    } else {
                        literal.append(c)
                    }
                } else if c == "\"" {
                    inString = true
                } else if c == "(" {
                    depth += 1
                } else if c == ")" {
                    depth -= 1
                }
                index = rest.index(after: index)
            }
            // A conditional appends one of two notes: every literal that stands alone is a note, joined pieces make one.
            notes.append(contentsOf: Self.notes(from: literals))
            rest = rest[index...]
        }
        return notes
    }

    private static func notes(from literals: [String]) -> [String] {
        // `A ... " + "... B` came out as consecutive pieces: a piece that starts in lower case or with "(" continues the one before.
        var out: [String] = []
        for piece in literals {
            if let first = piece.first, (first.isLowercase || first == "("), !out.isEmpty { out[out.count - 1] += piece } else { out.append(piece) }
        }
        return out
    }

    @Test("every note the policy core can attach has a catalogue entry")
    func everyNoteThePolicyCoreCanAttachHasACatalogueEntry() throws {
        let catalogue = try ShippedCatalogue.load()
        let found = try limitationNotes(in: "Verdict.swift") + limitationNotes(in: "NameEvaluation.swift")
        #expect(found.count >= 7)
        for note in found {
            #expect(DecisionLimitationText.texts.contains { $0.note == note || $0.note.hasPrefix(note) }, "the table lacks the core's note: \(note)")
        }
        for (note, shown) in DecisionLimitationText.texts {
            #expect(catalogue.text(shown, language: "de") != nil, "no German for the note: \(note)")
        }
    }

    @Test("a note the table does not know is shown as the engine wrote it")
    func noteTheTableDoesNotKnowIsShownAsTheEngineWroteIt() {
        #expect(DecisionLimitationText.text("something new") == "something new")
        #expect(DecisionLimitationText.text(DecisionLimitationText.texts[2].note) == DecisionLimitationText.texts[2].shown, "no catalogue, so the key shows")
    }
}
