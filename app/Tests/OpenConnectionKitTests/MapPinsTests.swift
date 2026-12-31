import CoreGraphics
import MapKit
import PolicyWire
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The pins over the live map: where they stand while the camera moves, and what lies under the pointer.
@MainActor struct MapPinsTests {
    private let size = CGSize(width: 800, height: 600)
    /// A part of the world with 1° W, 0° N in its middle.
    private var rect: MKMapRect {
        let middle = MKMapPoint(CLLocationCoordinate2D(latitude: 0, longitude: -1))
        return MKMapRect(x: middle.x - 40_000_000, y: middle.y - 30_000_000, width: 80_000_000, height: 60_000_000)
    }
    private func scene(
        name: GeoLabelLayout.Side? = nil, pills: [MapScene.Pill] = [], trailingInset: CGFloat = 0
    ) throws -> MapScene {
        var place = GeoMapFakes.place("a", city: "Berlin")
        (place.location.latitude, place.location.longitude) = (0, -1)
        let pin = try #require(MapScene.Pin(place, radius: 10, isChosen: false, isFaded: false, name: name))
        return MapScene(
            me: MyLocation(latitude: 40, longitude: -1, city: "Here"), arcs: [],
            pins: [pin], pills: pills, pillsHangBelow: true,
            isSatellite: false, showsRelief: false, trailingInset: trailingInset, bits: false)
    }
    private func camera(_ scene: MapScene) -> LiveCamera {
        let camera = LiveCamera()
        camera.scene = scene
        camera.show(rect, on: size)
        return camera
    }

    @Test("the pins stand where the camera is, and nowhere before it is known")
    func pinsFollowTheCamera() throws {
        let camera = LiveCamera()
        #expect(camera.projection == nil)
        camera.show(rect, on: size)
        let middle = CLLocationCoordinate2D(latitude: 0, longitude: -1)
        let still = try #require(camera.projection)
        let before = still(middle)
        #expect(abs(before.x - 400) < 0.01 && abs(before.y - 300) < 0.01)
        camera.show(rect.offsetBy(dx: 8_000_000, dy: 0), on: size)
        let moved = try #require(camera.projection)
        let after = moved(middle)
        #expect(abs(after.x - 320) < 0.01 && abs(after.y - 300) < 0.01)
    }

    @Test("a pin half over the edge of the map stays at that edge")
    func pinOverTheEdgeStays() throws {
        let point = try #require(StillPins.projection(of: rect, on: size))
        let left = MKMapPoint(x: rect.minX - 500_000, y: rect.midY).coordinate
        let right = MKMapPoint(x: rect.maxX + 500_000, y: rect.midY).coordinate
        #expect(abs(point(left).x + 5) < 0.01)
        #expect(abs(point(right).x - 805) < 0.01)
    }

    @Test("a pinch on a pin, its name or a pill is on a mark, one beside them or on the inspector is not")
    func marksUnderThePointer() throws {
        let camera = camera(try scene(name: .below))
        #expect(camera.hasMark(at: CGPoint(x: 400, y: 300)))
        #expect(camera.hasMark(at: CGPoint(x: 420, y: 322)), "the name below it")
        #expect(!camera.hasMark(at: CGPoint(x: 400, y: 270)))
        let nameless = self.camera(try scene())
        #expect(!nameless.hasMark(at: CGPoint(x: 420, y: 322)), "it shows no name")
        let covered = self.camera(try scene(trailingInset: 450))
        #expect(!covered.hasMark(at: CGPoint(x: 400, y: 300)), "the inspector lies over it")
        let pill = MapScene.Pill(
            id: "local", title: "Local Network", symbol: nil, isChosen: false, isDenied: false, coordinate: MyLocation(latitude: 0, longitude: 20, city: ""))
        let there = MKMapPoint(pill.coordinate.coordinate)
        let x = (there.x - rect.minX) / rect.width * 800
        let hanging = self.camera(try scene(pills: [pill]))
        #expect(hanging.hasMark(at: CGPoint(x: x, y: 314)), "it hangs below its place")
        #expect(!hanging.hasMark(at: CGPoint(x: x, y: 290)))
        #expect(!LiveCamera().hasMark(at: .zero))
    }

    @Test("the strip of Apple's logo and legal link is at the bottom on the left")
    func stripOfTheCredit() {
        let strip = AppleMapsCredit.strip(on: size)
        #expect(strip.minX == 0 && strip.maxY == 600)
        // MapKit's own labels in English: the logo from 10 to 60, the link from 70 to 99, both within the lowest 27 points.
        #expect(strip.contains(CGRect(x: 10, y: 573, width: 89, height: 17)))
    }

    @Test("the room of a name is the same however often it is asked for")
    func roomOfAName() {
        let first = PinName.size("Frankfurt", style: .caption1)
        #expect(first == PinName.size("Frankfurt", style: .caption1))
        #expect(first.width < PinName.size("Frankfurt am Main", style: .caption1).width)
        #expect(first.height < PinName.size("Frankfurt", style: .callout).height)
        for i in 0..<400 { _ = PinName.size("Place \(i)", style: .caption1) }
        #expect(first == PinName.size("Frankfurt", style: .caption1))
    }
}
