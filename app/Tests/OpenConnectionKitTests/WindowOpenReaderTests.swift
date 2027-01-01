import AppKit
import SwiftUI
import Testing
@testable import OpenConnectionKit

/// Whether a view learns in time that its window closes, so that it can let go of what it holds.
@MainActor struct WindowOpenReaderTests {
    private func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test("closing the window says closed, before the window is gone")
    func closingTheWindowSaysClosedBeforeTheWindowIsGone() {
        let window = window()
        let view = WindowOpenView()
        var seen: [Bool] = []
        view.onChange = { seen.append($0) }
        window.contentView?.addSubview(view)
        window.close()
        #expect(seen == [false])
    }

    @Test("another window's closing says nothing, nor does the old window's after a move")
    func anotherWindowsClosingSaysNothing() {
        let (first, second, other) = (window(), window(), window())
        let view = WindowOpenView()
        var seen: [Bool] = []
        view.onChange = { seen.append($0) }
        first.contentView?.addSubview(view)
        other.close()
        second.contentView?.addSubview(view)
        first.close()
        #expect(seen.isEmpty)
        second.close()
        #expect(seen == [false])
    }

    @Test("content shown only while open is taken down as the window closes")
    func contentShownOnlyWhileOpenIsTakenDownAsTheWindowCloses() {
        let window = window()
        window.contentView = NSHostingView(rootView: HeldWhileOpen())
        window.layoutIfNeeded()
        #expect(HeavyView.alive == 1)
        window.close()
        #expect(HeavyView.alive == 0)
    }

    @Test("a text left being edited in another window, or in a closed one, no longer takes Undo")
    func textInAWindowThatIsNotInFrontDoesNotTakeUndo() {
        let (writing, other) = (window(), window())
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        writing.contentView?.addSubview(text)
        let watch = TypingWatch()
        NotificationCenter.default.post(name: NSText.didBeginEditingNotification, object: text)
        #expect(watch.isTyping)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: other)
        #expect(!watch.isTyping)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: writing)
        #expect(watch.isTyping, "the text is still being edited where the person left it")
        writing.close()
        #expect(!watch.isTyping)
    }

    @Test("each window keeps its own unfinished text, so Undo acts on it again when the window comes back")
    func eachWindowKeepsItsOwnUnfinishedText() {
        let (first, second) = (window(), window())
        let texts = [first, second].map { window in
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
            window.contentView?.addSubview(text)
            return text
        }
        let watch = TypingWatch()
        func post(_ name: Notification.Name, _ object: Any) { NotificationCenter.default.post(name: name, object: object) }
        post(NSWindow.didBecomeKeyNotification, first)
        post(NSText.didBeginEditingNotification, texts[0])
        post(NSWindow.didBecomeKeyNotification, second)
        post(NSText.didBeginEditingNotification, texts[1])
        post(NSWindow.didBecomeKeyNotification, first)
        #expect(watch.isTyping, "AppKit does not say again that the first text is being changed")
        second.close()
        #expect(watch.isTyping, "another window's closing takes nothing from this one")
        post(NSText.didEndEditingNotification, texts[0])
        #expect(!watch.isTyping)
        post(NSWindow.didBecomeKeyNotification, first)
        #expect(!watch.isTyping)
    }

    @Test("a text that begins or ends in a window behind does not change what Undo does in the one in front")
    func aTextBehindLeavesUndoOfTheFrontWindowAlone() {
        let (front, behind) = (window(), window())
        let texts = [front, behind].map { window in
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
            window.contentView?.addSubview(text)
            return text
        }
        let watch = TypingWatch()
        func post(_ name: Notification.Name, _ object: Any) { NotificationCenter.default.post(name: name, object: object) }
        post(NSWindow.didBecomeKeyNotification, front)
        post(NSText.didBeginEditingNotification, texts[1])
        #expect(!watch.isTyping, "the front window has no unfinished text")
        post(NSText.didBeginEditingNotification, texts[0])
        post(NSText.didEndEditingNotification, texts[1])
        #expect(watch.isTyping, "the front window's text is still unfinished")
    }
}

private struct HeldWhileOpen: View {
    @State private var isOpen = true
    var body: some View {
        ZStack { if isOpen { Heavy() } }.frame(width: 200, height: 100).background { WindowOpenReader(isOpen: $isOpen) }
    }
}
private struct Heavy: NSViewRepresentable {
    func makeNSView(context: Context) -> HeavyView { HeavyView() }
    func updateNSView(_ view: HeavyView, context: Context) {}
    static func dismantleNSView(_ view: HeavyView, coordinator: ()) { HeavyView.alive -= 1 }
}
@MainActor private final class HeavyView: NSView {
    static var alive = 0
    init() {
        super.init(frame: .zero)
        Self.alive += 1
    }
    required init?(coder: NSCoder) { nil }
}
