import AppKit
import SwiftUI

/// The one place that says how things move. Three speeds, each for one purpose, so that the same kind of change looks the same on every
/// page. With Reduce Motion switched on in macOS, nothing moves: every change simply shows.
///
/// No other file calls `withAnimation` or `.animation` (`MotionTests` checks it).
enum Motion {
    /// The answer to a click right where it happened: a fold opens, a choice is ticked, a figure changes.
    case quick
    /// Something arrives, leaves or makes room for something else: a notice, a card, the next step.
    case standard
    /// The map's camera flies to other places.
    case camera

    var curve: Animation {
        switch self {
        case .quick: .easeOut(duration: 0.15)
        case .standard: .smooth(duration: 0.25)
        case .camera: .easeInOut(duration: 0.8)
        }
    }
    /// The curve, or none for a person who asked macOS for less movement.
    func curve(reduced: Bool) -> Animation? { reduced ? nil : curve }

    /// Makes a change that is seen moving.
    @MainActor static func run(_ motion: Motion, _ change: () -> Void) {
        withAnimation(motion.curve(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), change)
    }
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let motion: Motion
    let value: Value
    func body(content: Content) -> some View { content.animation(motion.curve(reduced: reduceMotion), value: value) }
}

extension View {
    /// Moves what changes in this view together with `value`.
    func motion<Value: Equatable>(_ motion: Motion, value: Value) -> some View { modifier(MotionModifier(motion: motion, value: value)) }
}

extension Binding {
    /// The same binding, whose changes are seen moving.
    @MainActor func moving(_ motion: Motion = .quick) -> Binding<Value> {
        Binding(get: { wrappedValue }, set: { new in Motion.run(motion) { wrappedValue = new } })
    }
}

extension AnyTransition {
    /// A strip that slides out from under the toolbar and back.
    @MainActor static var strip: AnyTransition { .move(edge: .top).combined(with: .opacity) }
    /// A panel that slides in from the edge it belongs to.
    @MainActor static func panel(from edge: Edge) -> AnyTransition { .move(edge: edge).combined(with: .opacity) }
    /// A card or a line that makes room for itself on a page.
    @MainActor static var card: AnyTransition { .opacity.combined(with: .scale(scale: 0.98, anchor: .top)) }
    /// The next step of an assistant comes from the right, the one before from the left.
    @MainActor static func step(forward: Bool) -> AnyTransition {
        .asymmetric(
            insertion: .offset(x: forward ? 40 : -40).combined(with: .opacity), removal: .offset(x: forward ? -40 : 40).combined(with: .opacity))
    }
}
