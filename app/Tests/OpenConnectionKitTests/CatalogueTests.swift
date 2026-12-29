import Foundation
import Testing
@testable import OpenConnectionKit

/// The shipped string catalogue (`Localizable.xcstrings`) and `tr`: every entry is translated with the same placeholders, every key used in
/// the sources exists, and without a catalogue `tr` answers the key.
struct CatalogueTests {
    private func catalog() throws -> [String: [String: Any]] {
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: ShippedCatalogue.url)) as? [String: Any])
        #expect(root["sourceLanguage"] as? String == "en")
        return try #require(root["strings"] as? [String: [String: Any]])
    }
    /// The German text of an entry; for an entry with plural variants, the text for "other", which has the key's placeholders.
    private func german(_ entry: [String: Any]) -> String? {
        let de = (entry["localizations"] as? [String: Any])?["de"] as? [String: Any]
        if let text = (de?["stringUnit"] as? [String: Any])?["value"] as? String { return text }
        let plural = (de?["variations"] as? [String: Any])?["plural"] as? [String: Any]
        return ((plural?["other"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
    }
    private func placeholders(_ s: String) -> [String] {
        (try! NSRegularExpression(pattern: "%(?:[0-9]+\\$)?(?:lld|ld|d|@|f)")).matches(in: s, range: NSRange(s.startIndex..., in: s)).map {
            String(s[Range($0.range, in: s)!])
        }.sorted()
    }

    @Test("every entry has a German translation with the same placeholders")
    func everyEntryHasAGermanTranslationWithTheSamePlaceholders() throws {
        let strings = try catalog()
        #expect(strings.count > 500)
        for (key, entry) in strings {
            let de = try #require(german(entry), "no German text for \(key)")
            #expect(!de.trimmingCharacters(in: .whitespaces).isEmpty, "\(key)")
            #expect(
                placeholders(de).map { $0.replacingOccurrences(of: "%[0-9]+\\$", with: "%", options: .regularExpression) } == placeholders(key),
                "placeholders differ for \(key)")
            #expect(de.hasSuffix("…") == (key.hasSuffix("…") || de.hasSuffix(" …") && key.hasSuffix("…")), "ellipsis differs for \(key)")
        }
    }

    @Test("German says Sie, never du")
    func germanSaysSieNeverDu() throws {
        let informal = "(?i)\\b(?:du|dich|dir|dein(?:e|er|em|en|es)?)\\b"
        let found = try catalog().compactMap { key, entry in
            german(entry)?.range(of: informal, options: .regularExpression) == nil ? nil : key
        }
        #expect(found.sorted() == [])
    }

    @Test("every tr key in the sources is in the catalogue")
    func everyTrKeyInTheSourcesIsInTheCatalogue() throws {
        let strings = try catalog()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Sources/OpenConnectionKit")
        var missing: [String] = []
        let re = try NSRegularExpression(pattern: "\\btr\\(\"((?:[^\"\\\\]|\\\\.)*)\"\\)")
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let key = String(text[Range(m.range(at: 1), in: text)!])
                if !key.contains("\\(") && strings[key] == nil { missing.append(key) }
            }
        }
        #expect(missing == [], "strings passed to tr() that the catalog lacks")
    }

    @Test("tr falls back to the key without a catalogue")
    func trFallsBackToTheKeyWithoutACatalogue() { #expect(tr("Some text with no entry") == "Some text with no entry") }
}
