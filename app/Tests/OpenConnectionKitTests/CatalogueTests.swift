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

    /// The literal texts in the sources that `pattern` captures.
    private func sourceTexts(_ pattern: String) throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Sources/OpenConnectionKit")
        var texts: [String] = []
        let re = try NSRegularExpression(pattern: pattern)
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            texts += re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range(at: 1), in: text)!]) }
        }
        return texts.filter { !$0.contains("\\(") }
    }
    /// Those of them the catalogue has no entry for.
    private func missingKeys(_ pattern: String) throws -> [String] {
        let strings = try catalog()
        return try sourceTexts(pattern).filter { strings[$0] == nil }
    }

    @Test("every tr key in the sources is in the catalogue")
    func everyTrKeyInTheSourcesIsInTheCatalogue() throws {
        #expect(try missingKeys("\\btr\\(\"((?:[^\"\\\\]|\\\\.)*)\"[,)]") == [], "strings passed to tr() that the catalog lacks")
    }

    /// "1 connections to 1 sites" was shown for a single connection.
    @Test("every text with a count has a form for one, in both languages")
    func everyTextWithACountHasAFormForOneInBothLanguages() throws {
        let strings = try catalog()
        let counted = try sourceTexts("\\btr\\(\\s*\"((?:[^\"\\\\]|\\\\.)*)\",\\s*count:")
        #expect(counted.count > 20)
        for key in counted {
            let languages = strings[key]?["localizations"] as? [String: Any]
            for language in ["en", "de"] {
                let plural = ((languages?[language] as? [String: Any])?["variations"] as? [String: Any])?["plural"] as? [String: Any]
                #expect(plural?["one"] != nil, "\(key) has no form for one in \(language)")
            }
        }
    }

    /// SwiftUI looks these texts up by itself, without `tr`, so a missing entry shows as English text in a German app. The title of the
    /// question window was one. Symbol names start with a small letter and are not texts.
    @Test("every title and label SwiftUI translates by itself is in the catalogue")
    func everyTitleAndLabelSwiftUITranslatesByItselfIsInTheCatalogue() throws {
        let views = "Window|WindowGroup|Text|Button|Label|Toggle|Section|Picker|Menu|TextField|LabeledContent|navigationTitle|help|accessibilityLabel"
        let missing = try missingKeys("\\b(?:\(views))\\(\"([A-Z](?:[^\"\\\\]|\\\\.)+)\"")
        #expect(missing.filter { $0 != "OpenConnection" } == [], "texts in views that the catalog lacks")
    }

    @Test("tr falls back to the key without a catalogue")
    func trFallsBackToTheKeyWithoutACatalogue() { #expect(tr("Some text with no entry") == "Some text with no entry") }
}
