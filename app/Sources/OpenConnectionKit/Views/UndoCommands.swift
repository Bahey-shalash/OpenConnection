import AppKit
import SwiftUI

/// Edit > Undo and Redo. While the person types, they act on the text, as everywhere on the Mac; otherwise on the last change of the rules.
struct UndoCommands: Commands {
    let history: ChangeHistory
    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(history.undoName.map { tr("Undo %@", $0) } ?? tr("Undo")) {
                if let text = Self.typing { if text.canUndo { text.undo() } } else { history.undo() }
            }.keyboardShortcut("z", modifiers: .command)
            Button(history.redoName.map { tr("Redo %@", $0) } ?? tr("Redo")) {
                if let text = Self.typing { if text.canRedo { text.redo() } } else { history.redo() }
            }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }
    /// The undo manager of the text field that is being edited.
    @MainActor private static var typing: UndoManager? { (NSApp.keyWindow?.firstResponder as? NSText)?.undoManager }
}
