import AppKit
import MapKit

/// Scrolling zooms the map around the pointer, as in most map apps, when the scroll comes from a mouse wheel (no gesture phase)
/// or with Option or Command held. Two-finger scrolling on a trackpad still pans and a pinch still zooms (MapKit's own). In a
/// virtual machine pinches never reach the guest's apps and scrolling arrives as wheel events, so this is how one zooms there.
@MainActor final class MapScrollZoom {
    static let shared = MapScrollZoom()
    private(set) var monitor: Any?
    /// The maps on screen now. The app hears of every scroll only while there is one: the monitor used to stay for good after the first map.
    private var maps: [LiveCamera] = []
    /// The map of a pinch that began on a pin.
    private weak var pinched: MKMapView?
    /// The map width is multiplied by 2^(-delta × factor): precise (pixel) deltas are much smaller than wheel lines.
    private static let preciseFactor = 0.006, lineFactor = 0.12
    private static let narrowest = MKMapRect.world.width / 200_000

    func start(_ map: LiveCamera) {
        maps.append(map)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
            let isTaken = event.type == .scrollWheel ? self?.zoom(event) : self?.pinch(event)
            return isTaken == true ? nil : event
        }
    }

    func stop(_ map: LiveCamera) {
        if let at = maps.firstIndex(where: { $0 === map }) { maps.remove(at: at) }
        guard maps.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// Zooms the map under the pointer and says whether it did (the event is then not passed on).
    private func zoom(_ event: NSEvent) -> Bool {
        let wheel = event.phase.isEmpty && event.momentumPhase.isEmpty
        guard wheel || !event.modifierFlags.isDisjoint(with: [.option, .command]), event.scrollingDeltaY != 0,
            let mapView = map(under: event)
        else { return false }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? Self.preciseFactor : Self.lineFactor)
        let scale = pow(2, -Double(delta))
        let visible = mapView.visibleMapRect
        let width = min(max(visible.width * scale, Self.narrowest), MKMapRect.world.width)
        let f = width / visible.width
        guard f != 1 else { return true }
        // The point under the pointer stays where it is.
        let anchor = MKMapPoint(mapView.convert(mapView.convert(event.locationInWindow, from: nil), toCoordinateFrom: mapView))
        let rect = MKMapRect(x: anchor.x - (anchor.x - visible.minX) * f, y: anchor.y - (anchor.y - visible.minY) * f, width: width, height: visible.height * f)
        mapView.setVisibleMapRect(rect, animated: false)
        return true
    }

    /// A pinch or a double tap with two fingers that begins on a pin is the map's, as it is beside the pin: AppKit gives it to the view in front, and
    /// the pins lie over the map. (Scrolling goes through them on its own.)
    private func pinch(_ event: NSEvent) -> Bool {
        // To its end the pinch stays with the map, although the pin moves away from under the pointer.
        guard let map = pinched ?? mapBehindPin(at: event) else { return false }
        if event.type == .smartMagnify {
            map.smartMagnify(with: event)
        } else {
            pinched = event.phase.isDisjoint(with: [.ended, .cancelled]) ? map : nil
            map.magnify(with: event)
        }
        return true
    }
    private func mapBehindPin(at event: NSEvent) -> MKMapView? {
        guard map(under: event) == nil else { return nil }
        return maps.first { camera in
            guard let view = camera.view, view.window === event.window else { return false }
            let point = view.convert(event.locationInWindow, from: nil)
            return view.bounds.contains(point) && camera.hasMark(at: point)
        }?.view
    }
    /// The map in front at the pointer.
    private func map(under event: NSEvent) -> MKMapView? {
        guard let front = event.window?.contentView?.hitTest(event.locationInWindow) else { return nil }
        return maps.compactMap(\.view).first { front.isDescendant(of: $0) }
    }
}
