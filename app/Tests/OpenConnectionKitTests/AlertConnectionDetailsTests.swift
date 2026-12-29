import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The box behind the alert's disclosure.
@MainActor struct AlertConnectionDetailsTests {
    /// The box on white, with a white strip under it.
    private struct Host: View {
        static let strip: CGFloat = 40
        @FocusState private var focused: Bool
        let request: AlertRequest
        var body: some View {
            AlertConnectionDetails(request: request, noteFieldFocused: $focused).frame(width: 444).padding(.bottom, Self.strip).background(Color.white)
        }
    }

    /// In the first live alert the Path line stood below the grey box, which was measured as if a long signature line took one row less.
    @Test("nothing is drawn below the box", arguments: ["com.example.a", "com.parallels.a-very-long-signing-identifier.that-goes-on.prltoolsd"])
    func nothingIsDrawnBelowTheBox(codeID: String) throws {
        let request = AlertRequest(
            flowID: "f", processPath: "/bin/a", processCodeID: codeID, processTeam: "4C6364ACXT", remoteAddress: "192.0.2.7", remotePort: 443)
        let host = NSHostingView(rootView: Host(request: request).appParts(AppGraph.testing()))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let scale = CGFloat(image.pixelsHigh) / host.bounds.height
        // The box ends where the strip starts. One point is left for its soft edge.
        let below = Int(((host.bounds.height - Host.strip + 1) * scale).rounded(.up))
        var drawn = 0
        for y in below..<image.pixelsHigh {
            for x in 0..<image.pixelsWide where (image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) < 0.9 { drawn += 1 }
        }
        #expect(drawn == 0, "\(drawn) dark points below the box")
    }
}
