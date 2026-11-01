import AppKit
import SwiftUI
import XCTest
@testable import OpenConnectionKit

/// The views take their paddings, radii, font sizes and colours from `Theme`; and the colour pairs of the tokens meet WCAG AA, except the
/// pairs recorded here as known exceptions.
final class ThemeTokensTests: XCTestCase {
    private var viewsFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenConnectionKit/Views", isDirectory: true)
    }
    private func viewFiles() throws -> [(name: String, lines: [String])] {
        try FileManager.default.contentsOfDirectory(at: viewsFolder, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "swift" && !["ThemeTokens.swift", "ThemeContrast.swift"].contains($0.lastPathComponent)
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

    func testNoViewPadsWithANumberOfItsOwn() throws {
        // `.padding(8)`, `.padding(.horizontal, 12)`, `.padding([.top], 6)`, and a number in a ternary or a sum inside the call.
        XCTAssertEqual(try offenders(#"\.padding\((?:[^()]*[,(] ?)?(?:\d+(?:\.\d+)?)\b(?! ?\*)"#), [])
    }
    func testNoViewRoundsACornerWithANumberOfItsOwn() throws {
        XCTAssertEqual(try offenders(#"(?:[cC]ornerRadius|[a-z]+Radius): (?:[a-z]+ \? )?\d"#), [])
    }
    func testNoViewSetsAFixedFontSizeWithANumberOfItsOwn() throws {
        // A size of its own: a number, or a number in a ternary. A size worked out from a tile's size (`size * 0.5`) is not.
        XCTAssertEqual(try offenders(#"\.system\(size: (?:\d|[^,)]*\? \d)"#), [])
    }
    func testNoViewBuildsAColourFromNumbers() throws {
        XCTAssertEqual(try offenders(#"Color\((?:red|white|hue)"#), [])
    }
    func testTheTokensKeepTheValuesTheViewsUsed() {
        XCTAssertEqual(Theme.cardCorner, 10)
        XCTAssertEqual([Theme.Spacing.pt2, Theme.Spacing.pt9, Theme.Spacing.pt20, Theme.Spacing.pt36], [2, 9, 20, 36])
        XCTAssertEqual([Theme.Radius.pt1, Theme.Radius.pt7, Theme.Radius.pt14, Theme.Radius.pt17], [1, 7, 14, 17])
        XCTAssertEqual([Theme.FontSize.pt12_5, Theme.FontSize.pt13_5, Theme.FontSize.pt54], [12.5, 13.5, 54])
    }

    // MARK: contrast

    private struct RGB {
        var r: Double, g: Double, b: Double
        /// `top` at `alpha` over `bottom`.
        static func blend(_ top: RGB, over bottom: RGB, alpha: Double) -> RGB {
            RGB(r: top.r * alpha + bottom.r * (1 - alpha), g: top.g * alpha + bottom.g * (1 - alpha), b: top.b * alpha + bottom.b * (1 - alpha))
        }
    }
    /// A colour in one appearance (gamma-encoded sRGB) and its own opacity.
    private func resolve(_ color: Color, dark: Bool) -> (rgb: RGB, opacity: Double) {
        var environment = EnvironmentValues()
        environment.colorScheme = dark ? .dark : .light
        let c = color.resolve(in: environment)
        return (RGB(r: Double(c.red), g: Double(c.green), b: Double(c.blue)), Double(c.opacity))
    }
    private func surface(_ s: ThemeSurface, dark: Bool) -> RGB {
        let window = resolve(Color(nsColor: .windowBackgroundColor), dark: dark).rgb
        switch s {
        case .window: return window
        case .panel:
            let tint = resolve(Color.secondary, dark: dark)
            return RGB.blend(tint.rgb, over: window, alpha: tint.opacity * 0.10)
        case .fixed(let color):
            let c = resolve(color, dark: dark)
            return RGB.blend(c.rgb, over: window, alpha: c.opacity)
        }
    }
    private func luminance(_ c: RGB) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }
    private func ratio(_ a: RGB, _ b: RGB) -> Double {
        let (hi, lo) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (hi + 0.05) / (lo + 0.05)
    }
    /// The contrast of a pair in one appearance, as the views draw it: the foreground (at its opacity) over the fill (at its opacity) over
    /// the surface.
    private func contrast(_ pair: ThemePair, dark: Bool) -> Double {
        let base = surface(pair.surface, dark: dark)
        let background =
            pair.fill.map { fill in
                let c = resolve(fill, dark: dark)
                return RGB.blend(c.rgb, over: base, alpha: c.opacity * pair.fillOpacity)
            } ?? base
        let f = resolve(pair.foreground, dark: dark)
        let foreground = RGB.blend(f.rgb, over: background, alpha: f.opacity * pair.foregroundOpacity)
        return ratio(foreground, background)
    }

    /// Pairs that fall short of their minimum today, with the ratio they have in the light and the dark appearance. They are listed for the
    /// interface rebuild; the colours are not changed to pass. A new failure, or one that changed, fails the test.
    private let knownExceptions: [String: (light: Double, dark: Double)] = [
        "Verdict mark on Allow": (2.22, 2.02), "Verdict mark on Ask": (2.31, 2.23),
        "Allow as text": (2.22, 8.25), "Deny as text": (3.57, 4.86), "Ask as text": (2.31, 7.47), "Deny as text on a panel": (3.20, 4.16),
        "Traffic capsule text on Sent": (2.74, 5.77), "Traffic capsule text on Received": (2.74, 5.76),
        "Symbol on a group tile": (2.16, 1.86), "Symbol on the app tile (top)": (2.78, 2.78),
        "Menu bar Sent on a light menu bar": (2.04, 2.04), "Menu bar Received on a light menu bar": (1.88, 1.88),
        "Denied ring on a pin's disc": (2.59, 2.49), "Ask ring on a pin's disc": (1.67, 1.62), "Quiet ring on a pin's disc": (2.68, 2.68)
    ]

    func testEveryColourPairMeetsWCAGAAExceptTheKnownOnes() {
        var report: [String] = []
        for pair in Theme.contrastPairs {
            let light = contrast(pair, dark: false)
            let dark = contrast(pair, dark: true)
            report.append("\(pair.name): light \(String(format: "%.2f", light)), dark \(String(format: "%.2f", dark)), needs \(pair.minimum)")
            let fails = light < pair.minimum || dark < pair.minimum
            if let known = knownExceptions[pair.name] {
                XCTAssertTrue(fails, "\(pair.name) passes now: remove it from the known exceptions")
                XCTAssertEqual(light, known.light, accuracy: 0.05, pair.name)
                XCTAssertEqual(dark, known.dark, accuracy: 0.05, pair.name)
            } else {
                XCTAssertFalse(fails, "\(pair.name) is below WCAG AA: light \(light), dark \(dark), needs \(pair.minimum)")
            }
        }
        print(report.joined(separator: "\n"))
        XCTAssertEqual(Set(Theme.contrastPairs.map(\.name)).count, Theme.contrastPairs.count, "pair names are unique")
        XCTAssertTrue(Set(knownExceptions.keys).isSubset(of: Set(Theme.contrastPairs.map(\.name))))
    }
}
