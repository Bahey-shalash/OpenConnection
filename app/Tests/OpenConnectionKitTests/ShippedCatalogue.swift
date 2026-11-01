import Foundation
import Testing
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
    private static let shared = Result { try load() }
    /// The file read once for the whole run: every test that installs a catalogue shares it, and nothing writes to it.
    static func cached() throws -> ShippedCatalogue { try shared.get() }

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

/// Makes `tr` answer from the shipped catalogue in one language for the test it is applied to, or for every test of the suite it is applied to.
///
/// The catalogue is a task-local value (`Catalogue.scoped`), not the process's: tests that run side by side each read their own, so a German
/// test cannot turn the text of another suite German, and a test with no trait reads the bundle, whose answer is the key.
///
///     @Test("the count reads in German", .shippedCatalogue("de")) func countReadsInGerman() { ... }
struct ShippedCatalogueTrait: TestTrait, SuiteTrait, TestScoping {
    let language: String
    var isRecursive: Bool { true }
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        let lookup = try ShippedCatalogue.cached().lookup(language: language)
        try await Catalogue.$scoped.withValue(lookup) { try await function() }
    }
}
extension Trait where Self == ShippedCatalogueTrait {
    /// `tr` answers from the shipped catalogue in `language` ("en" or "de") for the test.
    static func shippedCatalogue(_ language: String = "en") -> Self { Self(language: language) }
}

extension XCTestCase {
    /// For a suite not converted yet: makes `tr` answer from the shipped catalogue in `language` until the test ends. It sets the process-wide
    /// lookup, which is safe only because XCTest runs one test at a time and never beside the Swift Testing suites. Goes with the last XCTest suite.
    func useShippedCatalogue(language: String = "en") throws {
        let catalogue = try ShippedCatalogue.load()
        Catalogue.lookup = catalogue.lookup(language: language)
        addTeardownBlock { Catalogue.lookup = .bundle }
    }
}
