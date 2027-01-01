import AppKit
import Clocks
import SwiftUI

/// The one place that says how things move. Five ways, each for one purpose, so that the same kind of change looks the same on every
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
    /// A word turns into another, letter by letter.
    case word
    /// Something the person put somewhere lands there, and a page pulled past its end springs back. It swings a little.
    case lively

    var curve: Animation {
        switch self {
        case .quick: .easeOut(duration: 0.15)
        case .standard: .smooth(duration: 0.25)
        case .camera: .easeInOut(duration: 0.8)
        case .word: .spring(duration: 0.38, bounce: 0.22)
        case .lively: .spring(duration: 0.35, bounce: 0.3)
        }
    }
    /// The curve, or none for a person who asked macOS for less movement.
    func curve(reduced: Bool) -> Animation? { reduced ? nil : curve }

    /// Makes a change that is seen moving.
    @MainActor static func run(_ motion: Motion, _ change: () -> Void) {
        withAnimation(motion.curve(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), change)
    }
    /// Makes a change that is seen moving, and another when the movement has come to rest.
    @MainActor static func run(_ motion: Motion, _ change: () -> Void, then: @escaping () -> Void) {
        withAnimation(motion.curve(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), completionCriteria: .removed, change, completion: then)
    }
    /// Brings a window to another size or place, together with a `standard` change of what is in it. Where it grows it has the room at once:
    /// growing along, it came after its content and cut off the buttons at its lower edge. Where it shrinks it closes behind the content.
    @MainActor static func move(_ window: NSWindow, to frame: NSRect) {
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !WindowFitting.needsRoom(window.frame, for: frame) else {
            // Ends a movement that is still going on, which would take the window from here.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                window.animator().setFrame(frame, display: true)
            }
            return window.setFrame(frame, display: true)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
        }
    }
    /// Moves a page up by some points.
    @MainActor static func scroll(_ view: NSScrollView, by points: CGFloat) {
        let clip = view.contentView
        let target = NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + points)
        guard view.window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            clip.scroll(to: target)
            return view.reflectScrolledClipView(clip)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(target)
        } completionHandler: {
            MainActor.assumeIsolated { view.reflectScrolledClipView(clip) }
        }
    }
    /// Shows a window that says something in passing.
    @MainActor static func fadeIn(_ window: NSWindow) {
        window.alphaValue = 0
        window.orderFrontRegardless()
        fade(window, to: 1) {}
    }
    /// Closes a window, and says when it is gone. Closing and not only hiding it is what tells the app that it may tidy up (`DockPresence`).
    @MainActor static func fadeOut(_ window: NSWindow, then: @escaping @MainActor () -> Void) {
        fade(window, to: 0) {
            window.close()
            then()
        }
    }
    @MainActor private static func fade(_ window: NSWindow, to alpha: CGFloat, then: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            window.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated(then)
        }
    }
    /// Shows a few pictures one after the other, as in a blink.
    @MainActor static func frames<Frame>(_ frames: [Frame], show: (Frame) -> Void) async {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for frame in frames {
            show(frame)
            guard (try? await SystemClock().sleep(for: 0.08)) != nil else { return }
        }
    }
    /// Makes a change that is not seen moving, whatever happens around it: the first measurement of a page, for example.
    @MainActor static func still(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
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
    /// A page that answers the hand even where there is nothing more to scroll: it gives way and springs back.
    func alive() -> some View { scrollBounceBehavior(.always, axes: .vertical) }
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
