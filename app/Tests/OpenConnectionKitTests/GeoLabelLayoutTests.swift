import CoreGraphics
import Testing

@testable import OpenConnectionKit

/// Where the names beside the pins of the map go.
struct GeoLabelLayoutTests {
    private let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    private func pin(_ id: String, _ x: CGFloat, _ y: CGFloat) -> GeoLabelLayout.Pin {
        GeoLabelLayout.Pin(id: id, centre: CGPoint(x: x, y: y), radius: 10, label: CGSize(width: 60, height: 20))
    }
    private func disc(_ pin: GeoLabelLayout.Pin) -> CGRect { CGRect(x: pin.centre.x - 10, y: pin.centre.y - 10, width: 20, height: 20) }
    private func sides(_ pins: [GeoLabelLayout.Pin], taken: [CGRect] = [], limit: Int = 8) -> [String: GeoLabelLayout.Side] {
        GeoLabelLayout(bounds: bounds, taken: taken).sides(for: pins, among: pins.map(disc), limit: limit)
    }

    @Test("a name stands above its pin when there is room")
    func nameStandsAboveItsPinWhenThereIsRoom() {
        #expect(sides([pin("a", 100, 100), pin("b", 300, 200)]) == ["a": .above, "b": .above])
    }

    @Test("the less important of two neighbours moves its name out of the way")
    func lessImportantOfTwoNeighboursMovesItsName() {
        #expect(sides([pin("a", 100, 100), pin("b", 130, 100)]) == ["a": .above, "b": .below])
        #expect(sides([pin("b", 130, 100), pin("a", 100, 100)]) == ["b": .above, "a": .below])
    }

    @Test("no name covers another name, a pin or anything else that is taken, and none leaves the map")
    func noNameCoversAnything() {
        let pins: [GeoLabelLayout.Pin] = (0..<40).map { (i: Int) in
            let x: Int = 20 + (i * 37) % 360
            let y: Int = 20 + (i * 53) % 260
            return pin("p\(i)", CGFloat(x), CGFloat(y))
        }
        let me = CGRect(x: 180, y: 130, width: 36, height: 36)
        let placed = sides(pins, taken: [me], limit: 40)
        #expect(placed.count > 5, "some names find room")
        #expect(placed.count < 40, "not every name does")
        let names = pins.dropFirst().compactMap { p in placed[p.id].map { (p, GeoLabelLayout.frame(of: p, side: $0)) } }
        for (i, (owner, frame)) in names.enumerated() {
            #expect(bounds.contains(frame))
            #expect(!frame.intersects(me))
            #expect(!pins.contains { $0.id != owner.id && disc($0).intersects(frame) && !disc($0).contains(owner.centre) })
            #expect(!names[(i + 1)...].contains { $0.1.intersects(frame) })
        }
    }

    @Test("the most important pin keeps its name even where there is no room")
    func mostImportantPinKeepsItsName() {
        let wall = [CGRect(x: 0, y: 0, width: 400, height: 300)]
        #expect(sides([pin("a", 100, 100), pin("b", 300, 200)], taken: wall) == ["a": .above])
    }

    @Test("no more names than the limit, and a pin without room leaves its turn to the next one")
    func noMoreNamesThanTheLimit() {
        let spread = (0..<5).map { pin("p\($0)", CGFloat(40 + 80 * $0), 150) }
        #expect(Set(sides(spread, limit: 3).keys) == ["p0", "p1", "p2"])
        let hemmed = [pin("a", 60, 60), pin("full", 300, 100), pin("c", 60, 200)]
        #expect(Set(sides(hemmed, taken: [CGRect(x: 200, y: 40, width: 200, height: 120)], limit: 2).keys) == ["a", "c"])
    }

    @Test("on a picture of the map a name covers the printed one beside its pin, or is left out")
    func nameOnPictureCoversPrintedOne() {
        var layout = GeoLabelLayout(bounds: bounds, taken: [CGRect(x: 320, y: 180, width: 40, height: 40)])
        layout.choices = [.printed]
        let pins = [pin("a", 100, 100), pin("near", 185, 100), pin("blocked", 290, 200)]
        #expect(layout.sides(for: pins, among: pins.map(disc), limit: 8) == ["a": .printed, "near": .printed])
        let frame = GeoLabelLayout.frame(of: pins[0], side: .printed)
        #expect(frame.contains(CGRect(x: 114, y: 88, width: 55, height: 14)), "the printed name starts beside the pin and stands a little higher")
        let hidden = [pin("a", 100, 100), pin("under", 140, 100)]
        #expect(layout.sides(for: Array(hidden.reversed()), among: hidden.map(disc), limit: 8) == ["under": .printed], "no name hides another pin")
        layout.namesFirstAlways = false
        #expect(layout.sides(for: hidden, among: hidden.map(disc), limit: 8) == ["under": .printed], "nor does the first one, where nobody clicked")
    }
}
