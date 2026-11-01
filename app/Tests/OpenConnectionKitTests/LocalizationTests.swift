import XCTest
@testable import OpenConnectionKit

// MARK: localisation

final class LocalizationTests: XCTestCase {
    private var catalogURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Resources/Localizable.xcstrings")
    }
    private func catalog() throws -> [String: [String: Any]] {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
        XCTAssertEqual(root["sourceLanguage"] as? String, "en")
        return root["strings"] as! [String: [String: Any]]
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
    func testEveryEntryHasAGermanTranslationWithTheSamePlaceholders() throws {
        let strings = try catalog()
        XCTAssertGreaterThan(strings.count, 500)
        for (key, entry) in strings {
            let de = try XCTUnwrap(german(entry), "no German text for \(key)")
            XCTAssertFalse(de.trimmingCharacters(in: .whitespaces).isEmpty, key)
            XCTAssertEqual(
                placeholders(de).map { $0.replacingOccurrences(of: "%[0-9]+\\$", with: "%", options: .regularExpression) }, placeholders(key),
                "placeholders differ for \(key)")
            XCTAssertEqual(de.hasSuffix("…"), key.hasSuffix("…") || de.hasSuffix(" …") && key.hasSuffix("…"), "ellipsis differs for \(key)")
        }
    }
    func testEveryTrKeyInTheSourcesIsInTheCatalog() throws {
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
        XCTAssertEqual(missing, [], "strings passed to tr() that the catalog lacks")
    }
    func testTrFallsBackToTheKeyWithoutACatalog() { XCTAssertEqual(tr("Some text with no entry"), "Some text with no entry") }
}
