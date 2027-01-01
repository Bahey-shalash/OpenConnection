import AppKit
import PolicyCore
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The panel has one width. A control wider than that pushed every line out on the left, and they lost their first letters.
@MainActor struct MenuBarPanelWidthTests {
    private static let panelWidth: CGFloat = 340

    private func controls(in view: NSView) -> [NSView] { view.subviews.flatMap { ($0 is NSControl ? [$0] : []) + controls(in: $0) } }
    private func outside(_ graph: AppGraph) -> [CGRect] {
        let host = NSHostingView(rootView: MenuBarContent().appParts(graph))
        host.frame = CGRect(x: 0, y: 0, width: Self.panelWidth, height: 900)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
        }
        let all = controls(in: host)
        #expect(!all.isEmpty)
        return all.map { $0.convert($0.bounds, to: host) }.filter { $0.minX < 0 || $0.maxX > Self.panelWidth }
    }

    @Test("a profile with a long name does not make the panel wider than it is")
    func longProfileName() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.addProfile(Profile(id: "p", name: "Nachtprüfung mit einem sehr langen Namen 🦑 und noch ein paar Worten mehr"))
        graph.controls.activateProfile("p")
        #expect(outside(graph) == [])
    }

    @Test("long names keep to the width in German too", .shippedCatalogue("de"))
    func longNamesInGerman() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.addProfile(Profile(id: "p", name: "Nachtprüfung mit einem sehr langen Namen 🦑"))
        graph.controls.activateProfile("p")
        graph.verdicts.denyTemporarily(processPath: "/Applications/Ein Programm mit einem außerordentlich langen Namen für Prüfungen.app")
        #expect(outside(graph) == [])
    }
}
