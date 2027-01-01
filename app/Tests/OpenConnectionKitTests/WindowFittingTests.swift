import Foundation
import Testing

@testable import OpenConnectionKit

/// Where the question's window goes when its content is another size, and which of its rows takes the keyboard.
@MainActor struct WindowFittingTests {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)

    @Test("the top edge and the middle stay where they are when the content grows or shrinks")
    func topAndMiddleStay() {
        let before = CGRect(x: 500, y: 400, width: 480, height: 400)
        let grown = WindowFitting.frame(before, for: CGSize(width: 480, height: 570), bars: 30, on: screen)
        #expect(grown == CGRect(x: 500, y: 200, width: 480, height: 600))
        let badge = WindowFitting.frame(grown, for: CGSize(width: 100, height: 70), bars: 30, on: screen)
        #expect(badge == CGRect(x: 690, y: 700, width: 100, height: 100))
    }
    @Test("a window that would reach below the screen moves up, and one taller than the screen stands on its lower edge")
    func windowStaysOnTheScreen() {
        let low = CGRect(x: 500, y: 100, width: 480, height: 400)
        #expect(WindowFitting.frame(low, for: CGSize(width: 480, height: 670), bars: 30, on: screen).minY == 0)
        #expect(WindowFitting.frame(low, for: CGSize(width: 480, height: 1000), bars: 30, on: screen).minY == 0)
        #expect(WindowFitting.frame(low, for: CGSize(width: 480, height: 670), bars: 30, on: nil).minY == -200)
    }
    @Test("a window has the room before its content grows, and closes behind content that shrinks")
    func roomComesFirst() {
        let before = CGRect(x: 500, y: 400, width: 340, height: 529)
        #expect(WindowFitting.needsRoom(before, for: CGRect(x: 500, y: 370, width: 340, height: 559)))
        #expect(WindowFitting.needsRoom(before, for: CGRect(x: 480, y: 500, width: 380, height: 429)))
        #expect(!WindowFitting.needsRoom(before, for: CGRect(x: 500, y: 430, width: 340, height: 499)))
        #expect(!WindowFitting.needsRoom(before, for: before))
    }
    @Test("the Tab key stops at the picked row, and at the first one when the picked one is gone")
    func tabStopsAtThePickedRow() {
        let rows = ["a", "b"].map { ChoiceRows.Row(id: $0, title: $0) }
        #expect(ChoiceRows.stop(in: rows, picked: "b") == "b")
        #expect(ChoiceRows.stop(in: rows, picked: "gone") == "a")
        #expect(ChoiceRows.stop(in: [], picked: "b") == nil)
    }
}
