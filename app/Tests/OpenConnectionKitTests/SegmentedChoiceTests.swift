import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// "Block" on the page of one app blocked the app that was on the page before, because both stood on "Allow".
@MainActor struct SegmentedChoiceTests {
    @Observable final class Page {
        var app = "first"
        var access = ["first": "allow", "second": "allow"]
        /// The page refuses a change, as while rules are locked.
        var refuses = false
    }
    private struct Holder: View {
        let page: Page
        var body: some View {
            let app = page.app
            SegmentedChoice(
                "Access", selection: Binding(get: { page.access[app] }, set: { if !page.refuses { page.access[app] = $0 } }),
                options: [("allow", "Allow"), ("block", "Block")])
        }
    }
    private func show(_ page: Page) -> (host: NSView, window: NSWindow) {
        let host = NSHostingView(rootView: Holder(page: page))
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 60)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        settle(host)
        return (host, window)
    }
    private func settle(_ host: NSView) {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
        }
    }
    private func control(in view: NSView) -> NSSegmentedControl? {
        (view as? NSSegmentedControl) ?? view.subviews.lazy.compactMap { control(in: $0) }.first
    }
    private func pick(_ segment: Int, in host: NSView) throws {
        let control = try #require(control(in: host))
        control.selectedSegment = segment
        control.sendAction(control.action, to: control.target)
        settle(host)
    }

    @Test("a pick changes what the page shows now, not what it showed before")
    func pickGoesToTheShownApp() throws {
        let page = Page()
        let (host, window) = show(page)
        defer { window.close() }
        page.app = "second"
        settle(host)
        try pick(1, in: host)
        #expect(page.access == ["first": "allow", "second": "block"])
        #expect(control(in: host)?.selectedSegment == 1)
    }

    @Test("a pick that is refused does not stay on the control")
    func refusedPickGoesBack() throws {
        let page = Page()
        page.refuses = true
        let (host, window) = show(page)
        defer { window.close() }
        try pick(1, in: host)
        #expect(page.access["first"] == "allow")
        #expect(control(in: host)?.selectedSegment == 0)
    }
}
