import AppKit
import Foundation
import PolicyCore
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The views take their paddings, radii, font sizes and colours from `Theme`: no view uses a number or a colour of its own, and the tokens keep
/// the values the views used. The colour pairs of the tokens are in `ThemeTests+Contrast.swift`.
@MainActor struct ThemeTests {
    private var viewsFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenConnectionKit/Views", isDirectory: true)
    }
    private func viewFiles() throws -> [(name: String, lines: [String])] {
        try FileManager.default.contentsOfDirectory(at: viewsFolder, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "swift" && $0.lastPathComponent != "ThemeTokens.swift"
        }.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
    }
    private func offenders(_ pattern: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        var found: [String] = []
        for file in try viewFiles() {
            for (i, line) in file.lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                if regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil { found.append("\(file.name):\(i + 1): \(line)") }
            }
        }
        return found
    }

    @Test("no view pads with a number of its own")
    func noViewPadsWithANumberOfItsOwn() throws {
        // `.padding(8)`, `.padding(.horizontal, 12)`, `.padding([.top], 6)`, and a number in a ternary or a sum inside the call.
        #expect(try offenders(#"\.padding\((?:[^()]*[,(] ?)?(?:\d+(?:\.\d+)?)\b(?! ?\*)"#) == [])
    }

    @Test("no view rounds a corner with a number of its own")
    func noViewRoundsACornerWithANumberOfItsOwn() throws {
        #expect(try offenders(#"(?:[cC]ornerRadius|[a-z]+Radius): (?:[a-z]+ \? )?\d"#) == [])
    }

    @Test("no view sets a fixed font size with a number of its own")
    func noViewSetsAFixedFontSizeWithANumberOfItsOwn() throws {
        // A size of its own: a number, or a number in a ternary. A size worked out from a tile's size (`size * 0.5`) is not.
        #expect(try offenders(#"\.system\(size: (?:\d|[^,)]*\? \d)"#) == [])
    }

    @Test("no view builds a colour from numbers")
    func noViewBuildsAColourFromNumbers() throws {
        #expect(try offenders(#"Color\((?:red|white|hue)"#) == [])
    }

    @Test("the tokens keep the values the views used")
    func tokensKeepTheValuesTheViewsUsed() {
        #expect(Theme.cardCorner == 10)
        #expect([Theme.Spacing.pt2, Theme.Spacing.pt9, Theme.Spacing.pt20, Theme.Spacing.pt36] == [2, 9, 20, 36])
        #expect([Theme.Radius.pt3, Theme.Radius.pt7, Theme.Radius.pt14, Theme.Radius.pt17] == [3, 7, 14, 17])
        #expect([Theme.FontSize.pt12_5, Theme.FontSize.pt13_5, Theme.FontSize.pt34] == [12.5, 13.5, 34])
    }

    @Test("a verdict is tinted with the theme's token for it")
    func verdictIsTintedWithTheThemesTokenForIt() {
        #expect(Action.allow.tint == Theme.allow)
        #expect(Action.deny.tint == Theme.deny)
        #expect(Action.ask.tint == Theme.ask)
    }

    @Test("a group, a blocklist and a profile keep their colours")
    func groupBlocklistAndProfileKeepTheirColours() {
        #expect(Theme.Kind.allCases == [.group, .blocklist, .profile])
        #expect(Theme.Kind.group.tint == Color(red: 0.05, green: 0.46, blue: 0.50))
        #expect(Theme.Kind.blocklist.tint == Theme.denyFill)
        #expect(Theme.Kind.profile.tint == .indigo)
    }

    @Test("a row's buttons are faint only without pointer, keyboard focus and Increase Contrast")
    func rowButtonsInFull() {
        #expect(ShownOnHover.opacity(isHovered: false, hasFocus: false, contrast: .standard) < 1)
        #expect(ShownOnHover.opacity(isHovered: true, hasFocus: false, contrast: .standard) == 1)
        #expect(ShownOnHover.opacity(isHovered: false, hasFocus: true, contrast: .standard) == 1)
        #expect(ShownOnHover.opacity(isHovered: false, hasFocus: false, contrast: .increased) == 1)
        #expect(TrafficCapsule.Direction.sent.spokenName != TrafficCapsule.Direction.received.spokenName)
    }
}
