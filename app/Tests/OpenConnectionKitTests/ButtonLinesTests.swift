import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// Buttons that go to the next line before one of their titles is cut.
@MainActor struct ButtonLinesTests {
    private func height(inWidth width: CGFloat) -> CGFloat {
        let buttons = ButtonLines { ForEach(0..<4, id: \.self) { _ in Color.clear.frame(width: 100, height: 20) } }
        return NSHostingView(rootView: buttons.frame(width: width)).fittingSize.height
    }

    @Test(
        "buttons stand in one line where they fit, and in as many as they need where they do not",
        arguments: [(424, 20), (423, 48), (316, 48), (200, 104), (80, 104)] as [(CGFloat, CGFloat)])
    func buttonsTakeTheLinesTheyNeed(width: CGFloat, height: CGFloat) { #expect(self.height(inWidth: width) == height) }
}
