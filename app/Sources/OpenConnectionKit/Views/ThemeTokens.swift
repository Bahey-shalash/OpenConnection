import SwiftUI

// The views' numbers and colours, named once. Each token carries a value the views used before the tokens existed, so nothing moved.
// Where views used two values a point or two apart for the same purpose, both are kept and the difference is written down next to them,
// for the interface rebuild to merge. A test (`ThemeTokensTests`) holds the views to these tokens.

extension Theme {
    /// Paddings, in points. Same purpose, different value:
    /// - A card's inner padding: 8 (menu bar tiles, widgets), 10 (alert panels), 12 (DNS and tool cards), 14 (list headers), 16, 18 (alert
    ///   cards and inspectors) and 20 (sheets and pages).
    /// - A row's vertical padding: 2, 3, 4, 5, 6, 7, 8 and 9 across the lists, with 9 in the settings and section cards.
    /// - A pill or capsule's horizontal padding: 6, 7, 8, 9, 10, 12 and 14.
    enum Spacing {
        static let pt2: CGFloat = 2
        static let pt3: CGFloat = 3
        static let pt4: CGFloat = 4
        static let pt5: CGFloat = 5
        static let pt6: CGFloat = 6
        static let pt7: CGFloat = 7
        static let pt8: CGFloat = 8
        static let pt9: CGFloat = 9
        static let pt10: CGFloat = 10
        static let pt12: CGFloat = 12
        static let pt14: CGFloat = 14
        static let pt16: CGFloat = 16
        static let pt18: CGFloat = 18
        static let pt20: CGFloat = 20
        static let pt22: CGFloat = 22
        static let pt24: CGFloat = 24
        static let pt26: CGFloat = 26
        static let pt28: CGFloat = 28
        static let pt30: CGFloat = 30
        static let pt34: CGFloat = 34
        static let pt36: CGFloat = 36
    }

    /// Corner radii, in points. Same purpose, different value:
    /// - A symbol tile follows its size: 7 at 28, 8 at 32 to 34, 9 at 36 to 44.
    /// - A tinted block or banner: 6 (banners, row highlights, key caps), 7 (section bars), 8 (notices, cards in sheets).
    /// - A panel: 10 (`card`), 12, and 14 (the big panels, the alert badge and the glass panel).
    /// - A small tag: 5 (badges, the "Forever" tag), 4 and 3 (the smallest marks).
    enum Radius {
        static let pt1: CGFloat = 1
        static let pt3: CGFloat = 3
        static let pt5: CGFloat = 5
        static let pt6: CGFloat = 6
        static let pt7: CGFloat = 7
        static let pt8: CGFloat = 8
        static let pt9: CGFloat = 9
        static let pt10: CGFloat = 10
        static let pt12: CGFloat = 12
        static let pt14: CGFloat = 14
        /// Half of a 34-point round button.
        static let pt17: CGFloat = 17
    }

    /// Point sizes of the fixed-size fonts (the text styles stay `.body`, `.caption` and so on). The sizes of the symbols in tiles follow
    /// the tile: 13 to 16 in 28 to 32 point tiles, 17 to 22 in 36 to 44 point ones. The monitor list sets a program row at 13.5 and a
    /// row below it at 12.5.
    enum FontSize {
        static let pt8: CGFloat = 8
        static let pt10: CGFloat = 10
        static let pt12_5: CGFloat = 12.5
        static let pt13: CGFloat = 13
        static let pt13_5: CGFloat = 13.5
        static let pt14: CGFloat = 14
        static let pt15: CGFloat = 15
        static let pt17: CGFloat = 17
        static let pt20: CGFloat = 20
        static let pt22: CGFloat = 22
        static let pt24: CGFloat = 24
        static let pt26: CGFloat = 26
        static let pt34: CGFloat = 34
    }

    /// The widest a page's content gets, in points. Lines longer than this are hard to read, and a list wider than this makes the eye travel.
    enum Width {
        /// Pages with cards side by side: Home and Blocking.
        static let wide: CGFloat = 1040
        /// Pages with one column: every other page that scrolls.
        static let column: CGFloat = 760
        /// One question or one message in the middle of a page.
        static let question: CGFloat = 560
    }

    /// What a rule group, a blocklist and a profile are called by colour wherever they show: sidebar rows, headers, badges and sheets.
    enum Kind: CaseIterable {
        case group, blocklist, profile
        var tint: Color {
            switch self {
            case .group: Color(red: 0.05, green: 0.46, blue: 0.50)
            case .blocklist: denyFill
            case .profile: .indigo
            }
        }
    }

    /// One colour, two values: what it is on a light window and on a dark one.
    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
            })
    }
    /// The three verdicts as text and symbols: at least 4.5:1 on the window, on a panel and on their own pale tint, in both appearances.
    static let allow = adaptive(light: (0.06, 0.40, 0.20), dark: (0.36, 0.84, 0.54))
    static let deny = adaptive(light: (0.68, 0.13, 0.10), dark: (1, 0.56, 0.52))
    static let ask = adaptive(light: (0.52, 0.28, 0), dark: (1, 0.71, 0.33))
    /// The same verdicts as a filled shape with a white symbol or white words on it. A fill does not change with the appearance.
    static let allowFill = Color(red: 0.08, green: 0.50, blue: 0.25)
    static let denyFill = Color(red: 0.77, green: 0.16, blue: 0.16)
    static let askFill = Color(red: 0.70, green: 0.37, blue: 0.02)

    /// Upload / download, as in the monitor's traffic capsules and charts.
    static let sent = Color(red: 0.55, green: 0.31, blue: 0.80)
    static let received = Color(red: 0.16, green: 0.40, blue: 0.85)

    /// The colours of the map, which is always dark.
    enum Map {
        /// The fill of a pill and of a docked place.
        static let pill = Color(red: 0.20, green: 0.30, blue: 0.44)
        /// The thin arcs and the lines to the hanging pills.
        static let arc = Color(red: 0.78, green: 0.88, blue: 1)
        /// The lines to places where connections were allowed and blocked. Fixed, because the map stays dark when the app is light.
        static let allowed = Color(red: 0.36, green: 0.84, blue: 0.54)
        static let blocked = Color(red: 1, green: 0.56, blue: 0.52)
        /// My Location's disc.
        static let me = Color(red: 0.16, green: 0.25, blue: 0.40)
        /// A pin's ring when nothing there was denied.
        static let ring = Color(red: 0.36, green: 0.47, blue: 0.60)
        /// A pin's light disc.
        static let disc = Color(white: 0.86)
    }

    /// The two blues of the app's own icon tile in the welcome tour, top and bottom.
    static let appIconTop = Color(red: 0.20, green: 0.53, blue: 0.94)
    static let appIconBottom = Color(red: 0.16, green: 0.36, blue: 0.86)
}
