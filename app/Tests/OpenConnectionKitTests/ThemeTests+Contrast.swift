import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The colour pairs of the tokens meet WCAG AA.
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

    /// The names of the pairs, which are the cases of the contrast test.
    nonisolated static var pairNames: [String] { Theme.contrastPairs.map(\.name) }

    @Test("a colour pair meets WCAG AA in the light and the dark appearance", arguments: ThemeTests.pairNames)
    func colourPairMeetsWCAGAAInTheLightAndTheDarkAppearance(name: String) throws {
        let pair = try #require(Theme.contrastPairs.first { $0.name == name })
        let light = contrast(pair, dark: false)
        let dark = contrast(pair, dark: true)
        let fails = light < pair.minimum || dark < pair.minimum
        #expect(!fails, "\(pair.name) is below WCAG AA: light \(light), dark \(dark), needs \(pair.minimum)")
    }

    @Test("the pair names are unique")
    func pairNamesAreUnique() {
        #expect(Set(Theme.contrastPairs.map(\.name)).count == Theme.contrastPairs.count, "pair names are unique")
    }
}
