import Foundation
import XCTest
@testable import OpenConnectionKit

/// The shipped string catalogue, read as a test reads it: a test has no catalogue in its bundle, so `tr` would return the key. This reads
/// `Localizable.xcstrings` and answers in English (or German), with the plural variant a count asks for.
struct ShippedCatalogue: @unchecked Sendable {
    let strings: [String: [String: Any]]

    static var url: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Resources/Localizable.xcstrings")
    }
    static func load() throws -> ShippedCatalogue {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return ShippedCatalogue(strings: root["strings"] as! [String: [String: Any]])
    }

    private func localization(_ key: String, _ language: String) -> [String: Any]? {
        (strings[key]?["localizations"] as? [String: Any])?[language] as? [String: Any]
    }
    /// The text of an entry in a language; nil when the language has none (English entries without one are the key itself).
    func text(_ key: String, language: String) -> String? {
        (localization(key, language)?["stringUnit"] as? [String: Any])?["value"] as? String
    }
    /// The plural variants of an entry in a language, by category ("one", "other").
    func plural(_ key: String, language: String) -> [String: String]? {
        guard let plural = (localization(key, language)?["variations"] as? [String: Any])?["plural"] as? [String: Any] else { return nil }
        return plural.compactMapValues { (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String }
    }
    /// What `tr(key, count:)` gives in `language`, with the German or English plural rule (one for exactly 1).
    func counted(_ key: String, _ count: Int, _ names: [String], language: String) -> String {
        let format = plural(key, language: language).flatMap { $0[count == 1 ? "one" : "other"] } ?? key
        let arguments: [CVarArg] = [count] + names
        return String(format: format, arguments: arguments)
    }
    func lookup(language: String) -> Catalogue.Lookup {
        let copy = self
        return Catalogue.Lookup(
            text: { copy.text($0, language: language) ?? $0 },
            counted: { copy.counted($0, $1, $2, language: language) })
    }
}

extension XCTestCase {
    /// Makes `tr` answer from the shipped catalogue in `language` until the test ends.
    func useShippedCatalogue(language: String = "en") throws {
        let catalogue = try ShippedCatalogue.load()
        Catalogue.lookup = catalogue.lookup(language: language)
        addTeardownBlock { Catalogue.lookup = .bundle }
    }
}
