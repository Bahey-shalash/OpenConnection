import AppKit
import SwiftUI

/// Edit > Undo and Redo. While the person types, they act on the text, as everywhere on the Mac; otherwise on the last change of the rules.
struct UndoCommands: Commands {
    let history: ChangeHistory
    @State private var watch = TypingWatch()
    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(watch.title(tr("Undo"), history.undoName.map { tr("Undo %@", $0) })) {
                if watch.isTyping { if let text = Self.typing, text.canUndo { text.undo() } } else { history.undo() }
            }
            .keyboardShortcut("z", modifiers: .command).disabled(history.undoName == nil && !watch.isTyping)
            Button(watch.title(tr("Redo"), history.redoName.map { tr("Redo %@", $0) })) {
                if watch.isTyping { if let text = Self.typing, text.canRedo { text.redo() } } else { history.redo() }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(history.redoName == nil && !watch.isTyping)
        }
    }
    /// The undo manager of the text field that is being edited.
    @MainActor private static var typing: UndoManager? { (NSApp.keyWindow?.firstResponder as? NSText)?.undoManager }
}

/// Whether a text is being changed, so that the menu offers Undo for it. Every text field, search field and editor says when the first letter
/// changes and when it is left. One left behind in a window that lost the keys, or was closed, does not say so, and must not hold on to Undo.
@MainActor @Observable final class TypingWatch: NSObject {
    private(set) var isTyping = false
    /// The texts that were changed and not left yet. Each window has its own, and returning to one does not say again that it is being changed.
    @ObservationIgnored private let edited = NSHashTable<NSText>.weakObjects()
    @ObservationIgnored private weak var front: NSWindow?
    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(began), name: NSText.didBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(ended), name: NSText.didEndEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(cameToFront), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: nil)
    }
    /// What the menu says: `plain` while it acts on the text, the change of the rules by its name otherwise.
    func title(_ plain: String, _ change: String?) -> String { isTyping ? plain : change ?? plain }
    private func holdsText(_ window: Any?) -> Bool { edited.allObjects.contains { $0.window === window as? NSWindow } }
    @objc private func began(_ note: Notification) {
        if let text = note.object as? NSText { edited.add(text) }
        // A window behind can start and leave a text on its own. Menu commands go to the one in front.
        isTyping = front.map(holdsText) ?? true
    }
    @objc private func ended(_ note: Notification) {
        if let text = note.object as? NSText { edited.remove(text) }
        isTyping = front.map(holdsText) ?? false
    }
    @objc private func cameToFront(_ note: Notification) {
        front = note.object as? NSWindow
        isTyping = holdsText(front)
    }
    @objc private func closing(_ note: Notification) {
        if front == nil || front === note.object as? NSWindow, holdsText(note.object) { isTyping = false }
    }
}
