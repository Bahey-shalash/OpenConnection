import XCTest
@testable import OpenConnectionKit

/// All user text goes through the string catalogue: one lookup call, every key in the catalogue, and plural variants for counted text.
final class UserTextCatalogueTests: XCTestCase {
    private var sourcesFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenConnectionKit", isDirectory: true)
    }
    private func sources() throws -> [(name: String, text: String)] {
        var out: [(String, String)] = []
        for case let url as URL in FileManager.default.enumerator(at: sourcesFolder, includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
            out.append((url.lastPathComponent, try String(contentsOf: url, encoding: .utf8)))
        }
        return out
    }
    /// The first argument of every `tr(` call that is one literal (a multi-line literal has its line continuations joined), and whether the
    /// call passes `count:`. A literal with an interpolation is not a catalogue key and is skipped.
    private func calls() throws -> [(file: String, key: String, counted: Bool)] {
        let regex = try NSRegularExpression(pattern: #"\btr\(\s*(?:"""\n([\s\S]*?)\n\s*"""|"((?:[^"\\]|\\.)*)")(,\s*count:)?"#)
        var out: [(String, String, Bool)] = []
        for file in try sources() {
            for m in regex.matches(in: file.text, range: NSRange(file.text.startIndex..., in: file.text)) {
                var key: String
                if let r = Range(m.range(at: 1), in: file.text) {
                    key = String(file.text[r]).replacingOccurrences(of: #"\\\n\s*"#, with: "", options: .regularExpression)
                    key = key.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
                } else {
                    key = String(file.text[Range(m.range(at: 2), in: file.text)!])
                }
                key = key.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
                if key.contains("\\(") { continue }
                out.append((file.name, key, m.range(at: 3).location != NSNotFound))
            }
        }
        return out
    }
    private func placeholders(_ s: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "%(?:[0-9]+\\$)?(?:lld|llu|ld|u|d|@)")
        return regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).map {
            String(s[Range($0.range, in: s)!]).replacingOccurrences(of: "[0-9]+\\$", with: "", options: .regularExpression)
        }.sorted()
    }

    func testEveryKeyAskedForWithTrIsInTheCatalogue() throws {
        let catalogue = try ShippedCatalogue.load()
        let missing = Set(try calls().filter { catalogue.strings[$0.key] == nil }.map { "\($0.file): \($0.key)" })
        XCTAssertEqual(missing.sorted(), [])
        XCTAssertGreaterThan(try calls().count, 400, "the scan finds the calls")
    }
    /// `tr(count:one:other:)` shows a grouped count, so its two forms are ordinary entries.
    func testTheTwoFormsOfAGroupedCountAreInTheCatalogue() throws {
        let catalogue = try ShippedCatalogue.load()
        let regex = try NSRegularExpression(pattern: #"tr\(count: [^,]+, one: "((?:[^"\\]|\\.)*)", other: "((?:[^"\\]|\\.)*)"\)"#)
        var found = 0
        for file in try sources() {
            for m in regex.matches(in: file.text, range: NSRange(file.text.startIndex..., in: file.text)) {
                for group in 1...2 {
                    found += 1
                    let key = String(file.text[Range(m.range(at: group), in: file.text)!])
                    XCTAssertNotNil(catalogue.text(key, language: "de"), "\(file.name): no German for \(key)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(found, 2)
    }
    func testCountedTextAsksForAnEntryWithPluralVariants() throws {
        let catalogue = try ShippedCatalogue.load()
        let counted = try calls().filter(\.counted)
        XCTAssertGreaterThan(counted.count, 20)
        for call in counted {
            XCTAssertNotNil(catalogue.plural(call.key, language: "en"), "\(call.file): no English plural variants for \(call.key)")
            XCTAssertNotNil(catalogue.plural(call.key, language: "de"), "\(call.file): no German plural variants for \(call.key)")
        }
    }
    func testEveryPluralEntryHasOneAndOtherInBothLanguagesWithTheKeysPlaceholders() throws {
        let catalogue = try ShippedCatalogue.load()
        var plurals = 0
        for key in catalogue.strings.keys {
            for language in ["en", "de"] {
                guard let variants = catalogue.plural(key, language: language) else { continue }
                plurals += 1
                XCTAssertEqual(Set(variants.keys), ["one", "other"], "\(language) \(key)")
                for (category, text) in variants {
                    XCTAssertEqual(placeholders(text), placeholders(key), "\(language) \(category) placeholders differ for \(key)")
                }
            }
            if catalogue.plural(key, language: "en") != nil {
                XCTAssertNotNil(catalogue.plural(key, language: "de"), "English plural without a German one: \(key)")
                XCTAssertEqual(catalogue.plural(key, language: "en")?["other"], key, "the key is the English other form")
            }
        }
        XCTAssertGreaterThan(plurals, 40)
    }
    func testEnglishCountedTextCorrectsOneConnectionStyleText() throws {
        try useShippedCatalogue()
        XCTAssertEqual(tr("%lld connections", count: 1), "1 connection")
        XCTAssertEqual(tr("%lld connections", count: 0), "0 connections")
        XCTAssertEqual(tr("%lld connections", count: 2), "2 connections")
        XCTAssertEqual(tr("Cancelled %lld connection attempts by %@.", count: 3, "curl"), "Cancelled 3 connection attempts by curl.")
        XCTAssertEqual(tr(count: 1, one: "1 entry", other: "%@ entries"), "1 entry")
    }
    func testGermanCountedTextUsesTheGermanForms() throws {
        try useShippedCatalogue(language: "de")
        XCTAssertEqual(tr("%lld connections", count: 1), "1 Verbindung")
        XCTAssertEqual(tr("%lld connections", count: 5), "5 Verbindungen")
    }
    func testWithoutACatalogueTheKeyIsFilledIn() {
        XCTAssertEqual(tr("%lld things", count: 4), "4 things")
        XCTAssertEqual(tr("Hello %@, %lld", "x", 2), "Hello x, 2")
        XCTAssertEqual(tr("Plain"), "Plain")
    }
    /// The literal text that views hand to SwiftUI or to the components that look it up (`Note`, `Banner`, `SettingsRow` and so on) is a
    /// catalogue key. An interpolation stands for a placeholder of any kind. Literals joined with `+` count as one; a multi-line literal is
    /// not scanned.
    func testEveryLiteralTextAViewShowsIsInTheCatalogue() throws {
        let catalogue = try ShippedCatalogue.load()
        let views = [
            "Text", "Button", "Label", "Toggle", "Picker", "Section", "TextField", "LabeledContent", "Menu", "Link", "ProgressView", "Stepper",
            "ContentUnavailableView"
        ]
        let components = ["Note", "ToolNote", "CardSection", "CheckBlock", "OnOffSwitch", "StatusDot", "Banner", "CategoryHeader", "ToolCard", "InfoPanel"]
        let modifiers = ["help", "navigationTitle", "accessibilityLabel", "confirmationDialog", "alert"]
        let call = "(?:\\b(?:" + (views + components).joined(separator: "|") + ")\\(|\\.(?:" + modifiers.joined(separator: "|") + ")\\()"
        let named = #"(?:\b(?:label|title|detail|text|subtitle|caption|prompt): )"#
        let start = try NSRegularExpression(pattern: "(?:\(call)|\(named))\\s*\"(?!\"\")")
        var missing: Set<String> = []
        var checked = 0
        for file in try sources() where file.name != "SettingsPane.swift" {
            let text = file.text
            for m in start.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let key = Self.literal(in: text, after: Range(m.range, in: text)!.upperBound), Self.isText(key) else { continue }
                checked += 1
                // With an interpolation a literal percent sign is a format escape in the key.
                let shaped = key.contains(Self.hole) ? key.replacingOccurrences(of: "%", with: "%%") : key
                let found = key.contains(Self.hole) ? catalogue.strings.keys.contains { Self.matches(shaped, $0) } : catalogue.strings[key] != nil
                if !found { missing.insert("\(file.name): \(key.replacingOccurrences(of: Self.hole, with: "\\(…)"))") }
            }
        }
        XCTAssertGreaterThan(checked, 600, "the scan finds the literals")
        XCTAssertEqual(missing.sorted(), [])
    }
    private static let hole = "\u{0}"
    private static func isText(_ key: String) -> Bool {
        key.range(of: "[A-Za-z]{3}", options: .regularExpression) != nil && !key.hasPrefix("http") && !key.hasPrefix("com.")
    }
    /// The string literal that begins just after its opening quote at `index`, with each interpolation as `hole` and a `"..." + "..."`
    /// chain joined; nil when the literal ends the line with an interpolation we cannot follow.
    private static func literal(in text: String, after index: String.Index) -> String? {
        var out = ""
        var i = index
        while i < text.endIndex {
            let c = text[i]
            if c == "\\" {
                let next = text.index(after: i)
                guard next < text.endIndex else { return nil }
                if text[next] == "(" {
                    var depth = 1
                    var j = text.index(after: next)
                    while j < text.endIndex, depth > 0 {
                        if text[j] == "(" { depth += 1 } else if text[j] == ")" { depth -= 1 }
                        j = text.index(after: j)
                    }
                    out += hole
                    i = j
                    continue
                }
                out.append(text[next])
                i = text.index(after: next)
                continue
            }
            if c == "\"" {
                // `"a" + "b"`: continue with the next literal.
                let rest = text[text.index(after: i)...]
                if let join = rest.range(of: #"^\s*\+\s*\""#, options: .regularExpression) {
                    i = join.upperBound
                    continue
                }
                return out
            }
            if c == "\n" { return nil }
            out.append(c)
            i = text.index(after: i)
        }
        return nil
    }
    /// Whether a catalogue key has the shape of a literal whose interpolations are marked `hole`.
    private static func matches(_ literal: String, _ key: String) -> Bool {
        let parts = literal.components(separatedBy: hole).map(NSRegularExpression.escapedPattern(for:))
        let pattern = "^" + parts.joined(separator: "(?:%[0-9$]*(?:lld|llu|ld|u|d|@|lf))") + "$"
        return key.range(of: pattern, options: .regularExpression) != nil
    }
    func testOneLookupMechanismIsLeftInTheSources() throws {
        for file in try sources() { XCTAssertFalse(file.text.contains("String(localized:"), "\(file.name) looks text up with String(localized:), not tr") }
    }
}
