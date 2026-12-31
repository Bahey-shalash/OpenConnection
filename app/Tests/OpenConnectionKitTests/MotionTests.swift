import AppKit
import Foundation
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// Everything that moves in the app moves through `Motion`, so that Reduce Motion is honoured everywhere and the same kind of change looks the
/// same on every page.
@MainActor struct MotionTests {
    @Test("no view animates past Motion")
    func noViewAnimatesPastMotion() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenConnectionKit/Views", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: views, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        try #require(files.count > 20, "the views were found")
        var found: [String] = []
        for file in files where file.lastPathComponent != "Motion.swift" {
            for (i, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated()
            where line.contains("withAnimation(") || line.contains("withAnimation {") || line.contains(".animation(") {
                found.append("\(file.lastPathComponent):\(i + 1): \(line)")
            }
        }
        #expect(found == [])
    }

    @Test("with Reduce Motion nothing moves", arguments: [Motion.quick, .standard, .camera, .word, .lively])
    func withReduceMotionNothingMoves(motion: Motion) {
        #expect(motion.curve(reduced: true) == nil)
        #expect(motion.curve(reduced: false) == motion.curve)
    }

    @Test("a moving binding still writes its value")
    func movingBindingStillWritesItsValue() {
        var value = false
        let binding = Binding(get: { value }, set: { value = $0 }).moving(.standard)
        binding.wrappedValue = true
        #expect(value)
        #expect(binding.wrappedValue)
    }
}

extension MotionTests {
    /// `DockPresence` hears of the panel's end by its closing. A window that was only hidden left the app at the size the panel had brought it to.
    @Test("a window that fades out is closed and not only hidden", .timeLimit(.minutes(1)))
    @MainActor func fadingOutCloses() async {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        await confirmation("the closing is announced") { closed in
            let watcher = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { _ in closed() }
            await withCheckedContinuation { gone in Motion.fadeOut(window) { gone.resume() } }
            NotificationCenter.default.removeObserver(watcher)
        }
    }
}
