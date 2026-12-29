import SwiftUI

@testable import OpenConnectionKit

/// What a colour token is drawn over. The window and panel follow the appearance; the menu bar and the map have their own.
enum ThemeSurface: Equatable {
    /// The window's background.
    case window
    /// A panel: `Theme.panelBackground` over the window.
    case panel
    /// A fixed colour, such as the map's pins or the menu bar item's dark and light backgrounds.
    case fixed(Color)
}

/// A colour used for text or a symbol and the surface it sits on, with the contrast WCAG AA asks for that use: 4.5 for text and 3 for
/// symbols and large marks. `ThemeTests+Contrast.swift` holds every pair to its
/// minimum.
struct ThemePair {
    let name: String
    let foreground: Color
    /// Opacity of the foreground colour, for a colour drawn translucent over the surface.
    var foregroundOpacity = 1.0
    let surface: ThemeSurface
    /// A tint that a view draws behind the foreground, over the surface, at this opacity (a capsule or tile fill). nil: no fill.
    var fill: Color?
    var fillOpacity = 1.0
    let minimum: Double
    static let text = 4.5, symbol = 3.0
}

extension Theme {
    /// Every colour token with the surfaces it is used on.
    static let contrastPairs: [ThemePair] = [
        ThemePair(name: "Verdict mark on Allow", foreground: .white, surface: .window, fill: allowFill, minimum: ThemePair.symbol),
        ThemePair(name: "Verdict mark on Deny", foreground: .white, surface: .window, fill: denyFill, minimum: ThemePair.symbol),
        ThemePair(name: "Verdict mark on Ask", foreground: .white, surface: .window, fill: askFill, minimum: ThemePair.symbol),
        ThemePair(name: "Allow as text", foreground: allow, surface: .window, minimum: ThemePair.text),
        ThemePair(name: "Deny as text", foreground: deny, surface: .window, minimum: ThemePair.text),
        ThemePair(name: "Ask as text", foreground: ask, surface: .window, minimum: ThemePair.text),
        ThemePair(name: "Allow as text on a panel", foreground: allow, surface: .panel, minimum: ThemePair.text),
        ThemePair(name: "Deny as text on a panel", foreground: deny, surface: .panel, minimum: ThemePair.text),
        ThemePair(name: "Ask as text on a panel", foreground: ask, surface: .panel, minimum: ThemePair.text),
        ThemePair(name: "Allow as text on its own tint", foreground: allow, surface: .panel, fill: allow, fillOpacity: 0.12, minimum: ThemePair.text),
        ThemePair(name: "Deny as text on its own tint", foreground: deny, surface: .panel, fill: deny, fillOpacity: 0.12, minimum: ThemePair.text),
        ThemePair(name: "Ask as text on its own tint", foreground: ask, surface: .panel, fill: ask, fillOpacity: 0.12, minimum: ThemePair.text),
        ThemePair(name: "Traffic capsule text on Sent", foreground: .white, surface: .window, fill: sent, minimum: ThemePair.text),
        ThemePair(name: "Traffic capsule text on Received", foreground: .white, surface: .window, fill: received, minimum: ThemePair.text),
        ThemePair(name: "Symbol on a group tile", foreground: .white, surface: .window, fill: Kind.group.tint, minimum: ThemePair.symbol),
        ThemePair(name: "Symbol on a blocklist tile", foreground: .white, surface: .window, fill: Kind.blocklist.tint, minimum: ThemePair.symbol),
        ThemePair(name: "Symbol on a profile tile", foreground: .white, surface: .window, fill: Kind.profile.tint, minimum: ThemePair.symbol),
        ThemePair(name: "Symbol on the app tile (top)", foreground: .white, surface: .window, fill: appIconTop, minimum: ThemePair.symbol),
        ThemePair(name: "Symbol on the app tile (bottom)", foreground: .white, surface: .window, fill: appIconBottom, minimum: ThemePair.symbol),
        ThemePair(name: "Text on the alert's Allow button", foreground: .white, surface: .window, fill: allowFill, minimum: ThemePair.text),
        ThemePair(name: "Text on the alert's Block button", foreground: .white, surface: .window, fill: denyFill, minimum: ThemePair.text),
        ThemePair(name: "Map pill text", foreground: .white, surface: .window, fill: Map.pill, minimum: ThemePair.text),
        ThemePair(name: "My Location symbol", foreground: .white, surface: .window, fill: Map.me, minimum: ThemePair.symbol),
        ThemePair(name: "Denied ring on a pin's disc", foreground: denyFill, surface: .fixed(Map.disc), minimum: ThemePair.symbol),
        ThemePair(name: "Ask ring on a pin's disc", foreground: askFill, surface: .fixed(Map.disc), minimum: ThemePair.symbol),
        ThemePair(name: "Quiet ring on a pin's disc", foreground: Map.ring, surface: .fixed(Map.disc), minimum: ThemePair.symbol)
    ]
}
