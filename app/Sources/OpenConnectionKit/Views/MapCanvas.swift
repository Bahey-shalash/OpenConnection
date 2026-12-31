import AppKit
import MapKit
import SwiftUI

/// MapKit's own map view with the lines of a scene on it. `LivePins` lays the pins over it.
///
/// Not SwiftUI's `Map`: with any annotation on it that one draws without end in a window laid out by Auto Layout, and takes 200 MB for it.
/// Without annotations it rests, but Apple writes the names of the cities beside our pins as well.
struct MapCanvas: NSViewRepresentable {
    let scene: MapScene
    let isInteractive: Bool
    /// Where the camera is to be. `.automatic` leaves it where a hand put it.
    let position: MapCameraPosition
    /// What the map showed last, for a new map view while `position` is `.automatic`: the one before went away with the plot or the window.
    let lastShown: MKMapRect?
    /// The size the position was worked out for.
    let size: CGSize
    /// Is told what the map shows, with every frame of a flight.
    let camera: LiveCamera
    /// A hand moves the map.
    let taken: () -> Void
    /// What the map shows once the camera rests.
    let rested: (MKMapRect, MKCoordinateRegion) -> Void
    nonisolated static let tropics: [Double] = [66.56, 23.44, 0, -23.44, -66.56]

    func makeCoordinator() -> MapDriver { MapDriver(self) }
    func makeNSView(context: Context) -> MapHolder {
        let holder = MapHolder(size: size)
        context.coordinator.takeOver(holder)
        return holder
    }
    /// Only whether the change is animated counts: MapKit flies along its own curve, for a second, as SwiftUI's map does.
    func updateNSView(_ holder: MapHolder, context: Context) { context.coordinator.update(to: self, flying: context.transaction.animation != nil) }
    static func dismantleNSView(_ holder: MapHolder, coordinator: MapDriver) { coordinator.letGo() }
}

/// Holds the map view apart from SwiftUI. MapKit places its annotation views anew with every picture it draws. SwiftUI takes that for a change of
/// the layout of the view it was given and lays it out again, and a map that is laid out draws again: straight in SwiftUI, it never came to rest.
final class MapHolder: NSView {
    let map: MKMapView
    /// The size changes: called with true before and with false after it.
    var resizing: (Bool) -> Void = { _ in }

    /// In its later size from the start: a camera set for an empty view shows something else.
    init(size: CGSize) {
        map = MKMapView(frame: CGRect(origin: .zero, size: size))
        super.init(frame: map.frame)
        map.autoresizingMask = [.width, .height]
        addSubview(map)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(tr("World map of connections"))
    }
    required init?(coder: NSCoder) { nil }
    /// The names on the map, without the hidden markers, which are nameless buttons to MapKit.
    override func accessibilityChildren() -> [Any]? {
        map.accessibilityChildren()?.filter { Self.title(of: $0)?.isEmpty == false }
    }
    /// MapKit's items answer only to the old way of asking, which Swift marks as outdated.
    private static func title(of item: Any) -> String? {
        let ask = NSSelectorFromString("accessibilityAttributeValue:")
        guard let item = item as? NSObject, item.responds(to: ask) else { return nil }
        return item.perform(ask, with: NSAccessibility.Attribute.title.rawValue)?.takeUnretainedValue() as? String
    }
    override func setFrameSize(_ size: NSSize) {
        guard size != frame.size else { return super.setFrameSize(size) }
        resizing(true)
        super.setFrameSize(size)
        resizing(false)
    }
}

/// Keeps a map view the way a `MapCanvas` describes it. It touches only what changed, as MapKit draws for a while after every change.
@MainActor final class MapDriver: NSObject, MKMapViewDelegate {
    private var canvas: MapCanvas
    private var map: MKMapView?
    private var scene: MapScene?
    private var lines: [MapLine] = []
    /// The overlays of each of the lines, in the same order.
    private var drawn: [[DrawnLine]] = []
    private var markers: [MapSpot: MKPointAnnotation] = [:]
    private var position = MapCameraPosition.automatic
    /// The camera waits for the map to get its new size: set before, it showed too much afterwards.
    private var waitsForSize = false
    /// What MapKit reports now comes from here or from a new size, and not from a hand on the map.
    private var isOurs = false
    private var tellsSoon = false, restsSoon = false

    init(_ canvas: MapCanvas) { self.canvas = canvas }

    func takeOver(_ holder: MapHolder) {
        let map = holder.map
        self.map = map
        map.delegate = self
        map.appearance = NSAppearance(named: .darkAqua)
        map.isZoomEnabled = canvas.isInteractive
        map.isScrollEnabled = canvas.isInteractive
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.showsZoomControls = false
        map.register(HiddenMarker.self, forAnnotationViewWithReuseIdentifier: HiddenMarker.name)
        holder.resizing = { [weak self] in self?.resizing($0) }
        if canvas.position.rect == nil, canvas.position.region == nil, let last = canvas.lastShown {
            isOurs = true
            map.setVisibleMapRect(last, animated: false)
            isOurs = false
        }
        canvas.camera.view = map
        if canvas.isInteractive { MapScrollZoom.shared.start(canvas.camera) }
    }
    func letGo() {
        if canvas.isInteractive { MapScrollZoom.shared.stop(canvas.camera) }
        map?.delegate = nil
        map = nil
    }

    func update(to new: MapCanvas, flying: Bool) {
        canvas = new
        if new.scene != scene {
            dress(for: new.scene)
            draw(MapLine.all(of: new.scene))
            mark(MapSpot.all(of: new.scene))
            scene = new.scene
        }
        guard new.position != position, let map else { return }
        position = new.position
        waitsForSize = abs(map.bounds.width - new.size.width) > 1 || abs(map.bounds.height - new.size.height) > 1
        if !waitsForSize { aim(flying: flying) }
    }
    private func aim(flying: Bool) {
        isOurs = true
        if let rect = position.rect { map?.setVisibleMapRect(rect, animated: flying) }
        if let region = position.region { map?.setRegion(region, animated: flying) }
        isOurs = false
        // What came to rest is the flight before.
        if flying { restsSoon = false }
    }
    private func resizing(_ begins: Bool) {
        isOurs = begins
        guard !begins else { return }
        if waitsForSize {
            waitsForSize = false
            aim(flying: false)
        }
        restsSoon = true
        tellSoon()
    }

    private func dress(for new: MapScene) {
        guard new.isSatellite != scene?.isSatellite || new.showsRelief != scene?.showsRelief else { return }
        let elevation: MKMapConfiguration.ElevationStyle = new.showsRelief ? .realistic : .flat
        if new.isSatellite {
            let look = MKHybridMapConfiguration(elevationStyle: elevation)
            look.pointOfInterestFilter = .excludingAll
            map?.preferredConfiguration = look
        } else {
            let look = MKStandardMapConfiguration(elevationStyle: elevation, emphasisStyle: .default)
            look.pointOfInterestFilter = .includingAll
            map?.preferredConfiguration = look
        }
    }
    private func draw(_ wanted: [MapLine]) {
        for change in wanted.difference(from: lines) {
            switch change {
            case .remove(let at, _, _): map?.removeOverlays(drawn.remove(at: at))
            case .insert(let at, let line, _):
                let parts = line.parts
                let below = drawn[..<at].reduce(0) { $0 + $1.count }
                for (i, part) in parts.enumerated() { map?.insertOverlay(part, at: below + i, level: .aboveRoads) }
                drawn.insert(parts, at: at)
            }
        }
        lines = wanted
    }
    private func mark(_ wanted: Set<MapSpot>) {
        for (spot, marker) in markers where !wanted.contains(spot) {
            map?.removeAnnotation(marker)
            markers[spot] = nil
        }
        for spot in wanted where markers[spot] == nil {
            let marker = MKPointAnnotation()
            marker.coordinate = spot.coordinate
            markers[spot] = marker
            map?.addAnnotation(marker)
        }
    }

    // MARK: what MapKit says

    func mapView(_ map: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        (overlay as? DrawnLine)?.renderer ?? MKOverlayRenderer(overlay: overlay)
    }
    func mapView(_ map: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        map.dequeueReusableAnnotationView(withIdentifier: HiddenMarker.name, for: annotation)
    }
    func mapView(_ map: MKMapView, regionWillChangeAnimated animated: Bool) { if !isOurs { canvas.taken() } }
    func mapViewDidChangeVisibleRegion(_ map: MKMapView) { report(isResting: false) }
    func mapView(_ map: MKMapView, regionDidChangeAnimated animated: Bool) { report(isResting: true) }

    private func report(isResting: Bool) {
        guard isOurs else { return tell(isResting: isResting) }
        restsSoon = restsSoon || isResting
        tellSoon()
    }
    /// SwiftUI is in the middle of an update or a layout and takes no other change before it is through.
    private func tellSoon() {
        guard !tellsSoon else { return }
        tellsSoon = true
        Task {
            tellsSoon = false
            tell(isResting: restsSoon)
            restsSoon = false
        }
    }
    private func tell(isResting: Bool) {
        guard let map else { return }
        canvas.camera.show(map.visibleMapRect, on: map.bounds.size)
        if isResting { canvas.rested(map.visibleMapRect, map.region) }
    }
}

/// Stands unseen under a pin of ours, with its middle on the place, so that Apple's names make room for the pin. They do so for this kind of
/// annotation view alone.
private final class HiddenMarker: MKMarkerAnnotationView {
    static let name = "marker"
    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        alphaValue = 0
        isEnabled = false
        displayPriority = .required
        animatesWhenAdded = false
    }
    required init?(coder: NSCoder) { nil }
    /// It is larger than the pin over it, and a click beside that is one on the empty map.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
