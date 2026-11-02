import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The colour pairs of the tokens meet WCAG AA, except the pairs recorded here as known exceptions.
extension ThemeTests {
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
    /// The names of the pairs, which are the cases of the contrast test.
    nonisolated static var pairNames: [String] { Theme.contrastPairs.map(\.name) }

    private var knownExceptions: [String: (light: Double, dark: Double)] {
        [
            "Verdict mark on Allow": (2.22, 2.02), "Verdict mark on Ask": (2.31, 2.23),
            "Allow as text": (2.22, 8.25), "Deny as text": (3.57, 4.86), "Ask as text": (2.31, 7.47), "Deny as text on a panel": (3.20, 4.16),
            "Traffic capsule text on Sent": (2.74, 5.77), "Traffic capsule text on Received": (2.74, 5.76),
            "Symbol on a group tile": (2.16, 1.86), "Symbol on the app tile (top)": (2.78, 2.78),
            "Menu bar Sent on a light menu bar": (2.04, 2.04), "Menu bar Received on a light menu bar": (1.88, 1.88),
            "Denied ring on a pin's disc": (2.59, 2.49), "Ask ring on a pin's disc": (1.67, 1.62), "Quiet ring on a pin's disc": (2.68, 2.68)
        ]
    }

    @Test("a colour pair meets WCAG AA unless it is a known exception, whose ratios stay as recorded", arguments: ThemeTests.pairNames)
    func colourPairMeetsWCAGAAUnlessItIsAKnownExceptionWhoseRatiosStayAsRecorded(name: String) throws {
        let pair = try #require(Theme.contrastPairs.first { $0.name == name })
        let light = contrast(pair, dark: false)
        let dark = contrast(pair, dark: true)
        let fails = light < pair.minimum || dark < pair.minimum
        if let known = knownExceptions[pair.name] {
            #expect(fails, "\(pair.name) passes now: remove it from the known exceptions")
            #expect(abs(light - known.light) <= 0.05, "\(pair.name)")
            #expect(abs(dark - known.dark) <= 0.05, "\(pair.name)")
        } else {
            #expect(!fails, "\(pair.name) is below WCAG AA: light \(light), dark \(dark), needs \(pair.minimum)")
        }
    }

    @Test("the pair names are unique and every known exception names a pair")
    func pairNamesAreUniqueAndEveryKnownExceptionNamesAPair() {
        // The ratios of every pair, for the interface rebuild that will change the colours.
        let report = Theme.contrastPairs.map { pair in
            let light = String(format: "%.2f", contrast(pair, dark: false))
            let dark = String(format: "%.2f", contrast(pair, dark: true))
            return "\(pair.name): light \(light), dark \(dark), needs \(pair.minimum)"
        }
        print(report.joined(separator: "\n"))
        #expect(Set(Theme.contrastPairs.map(\.name)).count == Theme.contrastPairs.count, "pair names are unique")
        #expect(Set(knownExceptions.keys).isSubset(of: Set(Theme.contrastPairs.map(\.name))))
    }
}
