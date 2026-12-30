import AppKit
import PortsTestSupport
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// SwiftUI keeps the content of a closed window. The app's windows let go of theirs when the app rests.
@MainActor struct ReleasedAtRestTests {
    @Test("a window that closed a minute ago lets go of its content, and has it again before it opens")
    func aClosedWindowLetsGoOfItsContent() async {
        let clock = ManualClock()
        let rest = BackgroundRest(
            process: FakeAppProcess(), notes: RenewalNoteFile(url: URL(fileURLWithPath: "/oc-test/renewal.json"), fileSystem: InMemoryFileSystem()),
            clock: clock, predecessor: nil, switches: DevelopmentSwitches([:]))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ReleasedAtRest(rest: rest) { Page().frame(width: 200, height: 100) })
        window.layoutIfNeeded()
        #expect(PageView.alive == 1)
        window.close()
        rest.windowsChanged(open: false)
        #expect(PageView.alive == 1, "SwiftUI keeps it")
        await clock.waitForSleepers()
        clock.advance(by: BackgroundRest.release)
        await until("the app rests") { rest.isResting }
        // What LiveAppProcess.letGoOfMemory does for every closed window: a closed window is not laid out by itself.
        window.layoutIfNeeded()
        #expect(PageView.alive == 0)
        rest.wake()
        window.layoutIfNeeded()
        #expect(PageView.alive == 1)
        window.contentView = nil
    }
}

private struct Page: NSViewRepresentable {
    func makeNSView(context: Context) -> PageView { PageView() }
    func updateNSView(_ view: PageView, context: Context) {}
    static func dismantleNSView(_ view: PageView, coordinator: ()) { PageView.alive -= 1 }
}
@MainActor private final class PageView: NSView {
    static var alive = 0
    init() {
        super.init(frame: .zero)
        Self.alive += 1
    }
    required init?(coder: NSCoder) { nil }
}
