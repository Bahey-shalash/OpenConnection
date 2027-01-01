import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// A fold that opened at the lower edge of a page showed nothing but its turned arrow.
@MainActor struct UnfoldRevealTests {
    private static let visible = CGRect(x: 0, y: 100, width: 300, height: 400)

    @Test(
        "the page moves as far as the opened part needs, and never takes the fold's own row away",
        arguments: [
            (CGRect(x: 0, y: 200, width: 300, height: 100), 0.0), (CGRect(x: 0, y: 480, width: 300, height: 100), 92.0),
            (CGRect(x: 0, y: 480, width: 300, height: 900), 306.0), (CGRect(x: 0, y: 110, width: 300, height: 900), 0.0)
        ])
    func stepIsWhatItNeeds(content: CGRect, expected: CGFloat) {
        #expect(UnfoldReveal.Follower.step(to: content, visible: Self.visible, covered: 30, end: 2000) == expected)
    }

    @Test("it does not move past the end of the page")
    func stopsAtTheEnd() {
        let content = CGRect(x: 0, y: 480, width: 300, height: 100)
        #expect(UnfoldReveal.Follower.step(to: content, visible: Self.visible, covered: 0, end: 580) == 80)
    }

    private struct Page: View {
        let isOpen: Binding<Bool>
        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 280)
                    DisclosureGroup("More", isExpanded: isOpen) { Color.clear.frame(height: 200) }.disclosureGroupStyle(.wholeRow)
                }
            }
        }
    }
    @Observable final class Fold { var isOpen = false }
    private struct Holder: View {
        @Bindable var fold: Fold
        var body: some View { Page(isOpen: $fold.isOpen) }
    }

    @Test("a fold at the lower edge brings what it opens into view", arguments: [true, false])
    func foldComesIntoView(isMoving: Bool) async throws {
        let fold = Fold()
        let host = NSHostingView(rootView: Holder(fold: fold))
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        let scroll = try #require(scrollView(in: host))
        #expect(scroll.documentVisibleRect.minY == 0)
        if isMoving { Motion.run(.standard) { fold.isOpen = true } } else { fold.isOpen = true }
        for _ in 0..<2000 where scroll.documentVisibleRect.minY < 190 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(scroll.documentVisibleRect.minY >= 190)
    }

    @Test("a page that the keyboard scrolled up while a fold opens stays there")
    func pageScrolledByKeyboardStays() async throws {
        final class Page: NSView { override var isFlipped: Bool { true } }
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let page = Page(frame: CGRect(x: 0, y: 0, width: 300, height: 1000))
        scroll.documentView = page
        let fold = UnfoldReveal.Follower(frame: CGRect(x: 0, y: 280, width: 300, height: 20))
        page.addSubview(fold)
        fold.follow(1)
        fold.setFrameSize(CGSize(width: 300, height: 200))
        for _ in 0..<2_000 where scroll.documentVisibleRect.minY < 190 { await Task.yield() }
        try #require(scroll.documentVisibleRect.minY >= 190)
        // Page Up says nothing before it scrolls.
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        page.setFrameSize(CGSize(width: 300, height: 1001))
        for _ in 0..<2_000 { await Task.yield() }
        #expect(scroll.documentVisibleRect.minY == 0)
    }
}
