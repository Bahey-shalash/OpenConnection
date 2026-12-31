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
/// changes and when it is left.
@MainActor @Observable final class TypingWatch: NSObject {
    private(set) var isTyping = false
    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(began), name: NSText.didBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(ended), name: NSText.didEndEditingNotification, object: nil)
    }
    /// What the menu says: `plain` while it acts on the text, the change of the rules by its name otherwise.
    func title(_ plain: String, _ change: String?) -> String { isTyping ? plain : change ?? plain }
    @objc private func began() { isTyping = true }
    @objc private func ended() { isTyping = false }
}
