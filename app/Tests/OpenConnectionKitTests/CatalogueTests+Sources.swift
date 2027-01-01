import Foundation
import Testing

@testable import OpenConnectionKit

/// All user text goes through the string catalogue: one lookup call, every key in the catalogue, and plural variants for counted text. These tests
/// read the sources of `OpenConnectionKit` and the shipped catalogue.
extension CatalogueTests {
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
    private func pluralPlaceholders(_ s: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "%(?:[0-9]+\\$)?(?:lld|llu|ld|u|d|@)")
        return regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).map {
            String(s[Range($0.range, in: s)!]).replacingOccurrences(of: "[0-9]+\\$", with: "", options: .regularExpression)
        }.sorted()
    }

    @Test("every key asked for with tr is in the catalogue")
    func everyKeyAskedForWithTrIsInTheCatalogue() throws {
        let catalogue = try ShippedCatalogue.cached()
        let missing = Set(try calls().filter { catalogue.strings[$0.key] == nil }.map { "\($0.file): \($0.key)" })
        #expect(missing.sorted() == [])
        #expect(try calls().count > 400, "the scan finds the calls")
    }

    /// `tr(count:one:other:)` shows a grouped count, so its two forms are ordinary entries.
    @Test("the two forms of a grouped count are in the catalogue")
    func twoFormsOfAGroupedCountAreInTheCatalogue() throws {
        let catalogue = try ShippedCatalogue.cached()
        let regex = try NSRegularExpression(pattern: #"tr\(count: [^,]+, one: "((?:[^"\\]|\\.)*)", other: "((?:[^"\\]|\\.)*)"\)"#)
        var found = 0
        for file in try sources() {
            for m in regex.matches(in: file.text, range: NSRange(file.text.startIndex..., in: file.text)) {
                for group in 1...2 {
                    found += 1
                    let key = String(file.text[Range(m.range(at: group), in: file.text)!])
                    #expect(catalogue.text(key, language: "de") != nil, "\(file.name): no German for \(key)")
                }
            }
        }
        #expect(found >= 2)
    }

    @Test("counted text asks for an entry with plural variants")
    func countedTextAsksForAnEntryWithPluralVariants() throws {
        let catalogue = try ShippedCatalogue.cached()
        let counted = try calls().filter(\.counted)
        #expect(counted.count > 20)
        for call in counted {
            #expect(catalogue.plural(call.key, language: "en") != nil, "\(call.file): no English plural variants for \(call.key)")
            #expect(catalogue.plural(call.key, language: "de") != nil, "\(call.file): no German plural variants for \(call.key)")
        }
    }

    @Test("every plural entry has one and other in both languages with the key's placeholders")
    func everyPluralEntryHasOneAndOtherInBothLanguagesWithTheKeysPlaceholders() throws {
        let catalogue = try ShippedCatalogue.cached()
        var plurals = 0
        for key in catalogue.strings.keys {
            for language in ["en", "de"] {
                guard let variants = catalogue.plural(key, language: language) else { continue }
                plurals += 1
                #expect(Set(variants.keys) == ["one", "other"], "\(language) \(key)")
                for (category, text) in variants {
                    #expect(pluralPlaceholders(text) == pluralPlaceholders(key), "\(language) \(category) placeholders differ for \(key)")
                }
            }
            if catalogue.plural(key, language: "en") != nil {
                #expect(catalogue.plural(key, language: "de") != nil, "English plural without a German one: \(key)")
                #expect(catalogue.plural(key, language: "en")?["other"] == key, "the key is the English other form")
            }
        }
        #expect(plurals > 40)
    }

    /// The literal text that views hand to SwiftUI or to the components that look it up (`Note`, `Banner`, `SettingsRow` and so on) is a
    /// catalogue key. An interpolation stands for a placeholder of any kind. Literals joined with `+` count as one; the next test reads the
    /// multi-line ones.
    @Test("every literal text a view shows is in the catalogue")
    func everyLiteralTextAViewShowsIsInTheCatalogue() throws {
        let catalogue = try ShippedCatalogue.cached()
        let start = try NSRegularExpression(pattern: Self.beforeText + "\"(?!\"\")")
        var missing: Set<String> = []
        var checked = 0
        for file in try sources() where file.name != "SettingsPane.swift" {
            let text = file.text
            for m in start.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let key = Self.literal(in: text, after: Range(m.range, in: text)!.upperBound), Self.isText(key) else { continue }
                checked += 1
                if !Self.holds(catalogue, key) { missing.insert("\(file.name): \(key.replacingOccurrences(of: Self.hole, with: "\\(…)"))") }
            }
        }
        #expect(checked > 600, "the scan finds the literals")
        #expect(missing.sorted() == [])
    }

    @Test("every text a view shows that is written over several lines is in the catalogue")
    func everyMultiLineTextAViewShowsIsInTheCatalogue() throws {
        let catalogue = try ShippedCatalogue.cached()
        let block = try NSRegularExpression(pattern: Self.beforeText + #""""\n([\s\S]*?)\n\s*""""#)
        var missing: Set<String> = []
        var checked = 0
        for file in try sources() {
            for m in block.matches(in: file.text, range: NSRange(file.text.startIndex..., in: file.text)) {
                // As one line in plain quotes.
                let written = String(file.text[Range(m.range(at: 1), in: file.text)!]).trimmingCharacters(in: .whitespaces)
                let joined = written.replacingOccurrences(of: #"\\\n\s*"#, with: "", options: .regularExpression)
                let line = joined.replacingOccurrences(of: "\"", with: "\\\"") + "\""
                guard let key = Self.literal(in: line, after: line.startIndex), Self.isText(key) else { continue }
                checked += 1
                if !Self.holds(catalogue, key) { missing.insert("\(file.name): \(key.replacingOccurrences(of: Self.hole, with: "\\(…)"))") }
            }
        }
        #expect(checked > 10, "the scan finds the literals")
        #expect(missing.sorted() == [])
    }

    /// SwiftUI looks up a literal. Two joined with `+` are a `String`, which it shows as it is: in English, whatever the catalogue holds.
    @Test("no text that SwiftUI is to look up is joined from two literals")
    func noLookedUpTextIsJoined() throws {
        let call = "(?:\\b(?:" + Self.views.joined(separator: "|") + ")|\\.(?:" + Self.modifiers.joined(separator: "|") + "))"
        let joined = try NSRegularExpression(pattern: call + #"\(\s*"(?:[^"\\]|\\.)*"\s*\+\s*""#)
        let found = try sources().flatMap { file in
            joined.matches(in: file.text, range: NSRange(file.text.startIndex..., in: file.text)).map { m in
                "\(file.name): \(file.text[Range(m.range, in: file.text)!])"
            }
        }
        #expect(found == [])
    }

    private static let views = [
        "Text", "Button", "Label", "Toggle", "Picker", "Section", "TextField", "LabeledContent", "Menu", "Link", "ProgressView", "Stepper",
        "ContentUnavailableView"
    ]
    private static let modifiers = ["help", "navigationTitle", "accessibilityLabel", "confirmationDialog", "alert"]
    /// What stands before a text that a view shows: the view, the component or the modifier that takes it, or the name of the parameter.
    private static let beforeText: String = {
        let components = [
            "Note", "ToolNote", "CardSection", "CheckBlock", "OnOffSwitch", "StatusDot", "Banner", "CategoryHeader", "ToolCard", "InfoPanel", "PageCard",
            "EmptyRow", "ValueRow", "SheetPage", "RowField", "RowSwitch", "ProblemText", "WindowStrip"
        ]
        let call = "(?:\\b(?:" + (views + components).joined(separator: "|") + ")\\(|\\.(?:" + modifiers.joined(separator: "|") + ")\\()"
        let named = #"(?:\b(?:label|title|detail|text|subtitle|caption|prompt|button): )"#
        return "(?:\(call)|\(named))\\s*"
    }()
    private static func holds(_ catalogue: ShippedCatalogue, _ key: String) -> Bool {
        guard key.contains(hole) else { return catalogue.strings[key] != nil }
        // With an interpolation a literal percent sign is a format escape in the key.
        let shaped = key.replacingOccurrences(of: "%", with: "%%")
        return catalogue.strings.keys.contains { matches(shaped, $0) }
    }
    private static let hole = "\u{0}"
    private static func isText(_ key: String) -> Bool {
        key.range(of: "[A-Za-z]{3}", options: .regularExpression) != nil && !key.hasPrefix("http") && !key.hasPrefix("com.") && !key.hasSuffix(".example.com")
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

    /// The names are looked up by variable, so the scan of the literals does not see them.
    @Test("every plain name of a macOS helper has German")
    func everyPlainNameOfAMacOSHelperHasGerman() throws {
        let catalogue = try ShippedCatalogue.cached()
        #expect(Set(AppName.plainNames.values).filter { catalogue.text($0, language: "de") == nil }.sorted() == [])
    }

    @Test("one lookup mechanism is left in the sources")
    func oneLookupMechanismIsLeftInTheSources() throws {
        for file in try sources() { #expect(!file.text.contains("String(localized:"), "\(file.name) looks text up with String(localized:), not tr") }
    }
}
