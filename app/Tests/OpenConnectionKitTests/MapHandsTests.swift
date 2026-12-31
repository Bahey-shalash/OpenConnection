import AppKit
import CoreGraphics
import MapKit
import Testing
@testable import OpenConnectionKit

/// Clicks and drags on the map.
@MainActor struct MapHandsTests {
    @Test("a point of the view and its place on the earth go back and forth")
    func pointAndPlaceGoBackAndForth() throws {
        let size = CGSize(width: 800, height: 600)
        let rect = MKMapRect(x: 100_000_000, y: 80_000_000, width: 40_000_000, height: 30_000_000)
        let found = try #require(MapHands.coordinate(at: CGPoint(x: 200, y: 450), showing: rect, on: size))
        let project = try #require(StillPins.projection(of: rect, on: size))
        #expect(abs(project(found).x - 200) < 0.5 && abs(project(found).y - 450) < 0.5)
        #expect(MapHands.coordinate(at: .zero, showing: rect, on: .zero) == nil)
    }

    @Test("the scope button frames the selection first and the world after that or without a selection")
    func scopeFramesTheSelectionThenTheWorld() {
        #expect(!MapHands.scopeShowsWorld(hasSelection: true, movedByHand: true))
        #expect(MapHands.scopeShowsWorld(hasSelection: true, movedByHand: false))
        #expect(MapHands.scopeShowsWorld(hasSelection: false, movedByHand: true))
        #expect(MapHands.scopeShowsWorld(hasSelection: false, movedByHand: false))
    }

    @Test("a click on a pin is not a click on the empty map")
    func aClickOnAPinIsNotEmpty() {
        let pin = CGRect(x: 10, y: 10, width: 20, height: 20)
        #expect(!MapHands.isEmpty(CGPoint(x: 15, y: 15), between: [pin]))
        #expect(MapHands.isEmpty(CGPoint(x: 50, y: 15), between: [pin]))
    }

    @Test("a key pressed right after a click on the map is not asked how often it was clicked")
    func aKeyIsNoLaterClick() throws {
        func click(_ count: Int) -> NSEvent? {
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: count,
                pressure: 0)
        }
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "a",
                charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        #expect(!MapHands.isLaterClick(key))
        #expect(!MapHands.isLaterClick(nil))
        #expect(!MapHands.isLaterClick(try #require(click(1))))
        #expect(MapHands.isLaterClick(try #require(click(2))))
    }
}
