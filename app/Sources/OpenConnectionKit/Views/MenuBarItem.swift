import AppKit
import Clocks
import SwiftUI

/// The octopus in the menu bar. A click turns protection off and on, a click with two fingers opens the panel. Someone who does not want the easy
/// click has the panel on a click and a menu on the other.
///
/// It is the app's own status item: with SwiftUI's `MenuBarExtra` macOS keeps every plain click to itself and opens the panel.
@MainActor final class MenuBarItem: NSObject {
    /// What the item opens. Each is built when it opens and goes when it closes.
    struct Parts {
        var panel: () -> NSView
        /// What a click that turned protection off, or ended Block Everything, says under the item.
        var callout: (_ answer: MenuBarModel.Answer, _ close: @escaping () -> Void) -> NSView
        var menu: () -> NSMenu
    }
    private let model: MenuBarModel
    private let navigator: Navigator
    private let parts: Parts
    private var item: NSStatusItem?
    private var removal: NSKeyValueObservation?
    private lazy var face = MenuBarFace { [weak self] pose, look in
        self?.item?.button?.image = MenuBarPicture.image(pose, figures: look.figures, isWarning: look.status.isWarning)
    }
    /// The click that the callout under the item is about.
    private var said: MenuBarModel.Answer?
    private lazy var window = MenuBarWindow { [weak self] in self?.windowClosed() }
    /// The press that is going on began with the panel open, or closed it. Letting go does nothing more.
    private var pressIsUsed = false
    /// When the button was last let go: the event that was answered then says nothing about the next press.
    private var lastClick: TimeInterval?

    init(model: MenuBarModel, navigator: Navigator, parts: Parts) {
        self.model = model
        self.navigator = navigator
        self.parts = parts
        super.init()
        navigator.panelOpener = { [weak self] in self?.togglePanel() ?? false }
        follow()
    }

    /// Draws the item, and again whenever something it shows changes. Nothing else wakes it.
    private func follow() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }
    private func update() {
        guard model.isShown else { return remove() }
        let button = (item ?? add()).button
        let look = model.look
        model.followDenials()
        face.show(look)
        button?.toolTip = look.tip
        // The button drops a name given to itself. Its cell keeps it.
        button?.cell?.setAccessibilityLabel(look.name)
        if window.isShowing(.callout), let said, !model.stillHolds(said) { window.close(atOnce: true) }
    }

    // MARK: the item

    private func add() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "OpenConnection"
        item.behavior = .removalAllowed
        // Dragged out once, it would stay out although Settings say it is shown.
        item.isVisible = true
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp])
        removal = item.observe(\.isVisible) { [weak self] _, _ in
            Task { @MainActor in if let self, self.item?.isVisible == false { self.model.wasRemoved() } }
        }
        self.item = item
        return item
    }
    private func remove() {
        guard let item else { return }
        window.close()
        removal?.invalidate()
        removal = nil
        face.forget()
        self.item = nil
        NSStatusBar.system.removeStatusItem(item)
    }

    // MARK: clicks

    @objc private func clicked() {
        guard let event = NSApp.currentEvent, MenuBarModel.isClick(at: event.timestamp, now: SystemClock().uptime(), answered: lastClick) else {
            answer(.pressed)
            return
        }
        switch event.type {
        case .leftMouseDown, .rightMouseDown: pressed(event)
        case .leftMouseUp, .rightMouseUp:
            lastClick = event.timestamp
            if !pressIsUsed { answer(.primary) }
            pressIsUsed = false
        default: answer(.pressed)
        }
        // The button lets go of its look when the click is over.
        Task { item?.button?.highlight(window.isShowing(.panel)) }
    }
    /// What opens comes with the press, as it does from other items. The click that switches protection waits until the button is let go, and
    /// moving away before that takes it back.
    private func pressed(_ event: NSEvent) {
        let isSecondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        // With Command held down the person is moving the item along the menu bar.
        pressIsUsed = window.closesForPress(at: event.timestamp) || event.modifierFlags.contains(.command)
        guard !pressIsUsed, isSecondary || !model.clickSwitches else { return }
        pressIsUsed = true
        answer(isSecondary ? .secondary : .primary)
    }
    private func answer(_ click: MenuBarModel.Click) {
        let answer = model.answer(to: click)
        window.close(atOnce: window.isShowing(.callout))
        model.carryOut(answer)
        switch answer {
        case .turnOff, .unblock:
            said = answer
            window.show(.callout, parts.callout(answer) { [weak self] in self?.closeCallout() }, under: item?.button)
        case .turnOn: break
        case .answerQuestion: model.bringUpQuestion(in: navigator)
        case .openPanel: openPanel()
        case .openMenu:
            guard let button = item?.button else { return }
            parts.menu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 4 : -4), in: button)
        }
    }
    private func closeCallout() { if window.isShowing(.callout) { window.close() } }
    private func openPanel() {
        navigator.panelCloser = { [weak self] in self?.window.close() }
        window.show(.panel, parts.panel(), under: item?.button)
        item?.button?.highlight(true)
    }
    /// For the shortcut. False without an item to open it from.
    private func togglePanel() -> Bool {
        guard item != nil else { return false }
        if window.isShowing(.panel) { window.close() } else { openPanel() }
        return true
    }
    private func windowClosed() {
        navigator.panelCloser = nil
        item?.button?.highlight(false)
    }
}

/// Draws one look after the other. A new face comes with a blink. New figures simply show.
@MainActor final class MenuBarFace {
    private let draw: (Octopus.Pose, MenuBarModel.Look) -> Void
    private var pose: Octopus.Pose?
    /// What is to be seen when the blink is over. The figures may have changed since it began.
    private var look: MenuBarModel.Look?
    private(set) var blinking: Task<Void, Never>?
    init(draw: @escaping (Octopus.Pose, MenuBarModel.Look) -> Void) { self.draw = draw }

    func show(_ look: MenuBarModel.Look) {
        let new = look.status.face
        self.look = look
        guard pose != new else {
            if blinking == nil { draw(new, look) }
            return
        }
        let between = pose.map { Octopus.blink(from: $0, to: new) } ?? []
        pose = new
        blinking?.cancel()
        blinking = Task { [weak self] in
            await Motion.frames(between) { self?.drawLatest($0) }
            guard !Task.isCancelled else { return }
            self?.drawLatest(new)
            self?.blinking = nil
        }
    }
    private func drawLatest(_ pose: Octopus.Pose) { if let look { draw(pose, look) } }
    func forget() {
        blinking?.cancel()
        (pose, look, blinking) = (nil, nil, nil)
    }
}
