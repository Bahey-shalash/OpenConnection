import CoreGraphics
import MapKit

/// What a click or a drag on the map means: where on the earth a point of the view is, and what stands under it.
enum MapHands {
    /// The inverse of `StillPins.projection`: the coordinate at a point of a view of `size` that shows `rect`.
    static func coordinate(at point: CGPoint, showing rect: MKMapRect, on size: CGSize) -> CLLocationCoordinate2D? {
        guard rect.width > 0, rect.height > 0, size.width > 0, size.height > 0 else { return nil }
        var x = (rect.minX + Double(point.x / size.width) * rect.width).truncatingRemainder(dividingBy: MKMapRect.world.width)
        if x < 0 { x += MKMapRect.world.width }
        let y = min(max(rect.minY + Double(point.y / size.height) * rect.height, 0), MKMapRect.world.height)
        return MKMapPoint(x: x, y: y).coordinate
    }

    /// The scope button frames the selection; pressed again, or with nothing selected, it shows the whole world. `movedByHand` is false
    /// while the camera still frames the selection.
    static func scopeShowsWorld(hasSelection: Bool, movedByHand: Bool) -> Bool { !hasSelection || !movedByHand }

    /// A click on a pin or a pill is that pin's, not a click on the empty map.
    static func isEmpty(_ point: CGPoint, between areas: [CGRect]) -> Bool { !areas.contains { $0.contains(point) } }
}
