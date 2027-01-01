import MapKit
import SwiftUI

/// A place on the live map, whatever stands there.
struct MapSpot: Hashable {
    let latitude: Double, longitude: Double
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    /// Where the pins and My Location stand.
    static func all(of scene: MapScene) -> Set<MapSpot> {
        Set(scene.pins.map { MapSpot(latitude: $0.latitude, longitude: $0.longitude) } + [MapSpot(scene.me)])
    }
}
extension MapSpot {
    init(_ location: MyLocation) { self.init(latitude: location.latitude, longitude: location.longitude) }
}

/// A line on the live map: from where to where, and how it looks.
struct MapLine: Hashable {
    enum Look: Hashable { case circle, thin, shade, allowed, mixed, blocked, hanging, chosen }
    let look: Look
    let from: MapSpot, to: MapSpot

    /// Every line of a scene, the lowest first.
    static func all(of scene: MapScene) -> [MapLine] {
        let me = MapSpot(scene.me)
        // Arctic circle, tropics, equator and Antarctic circle as thin dashed lines.
        var lines = MapCanvas.tropics.map { MapLine(look: .circle, from: MapSpot(latitude: $0, longitude: -180), to: MapSpot(latitude: $0, longitude: 180)) }
        for arc in scene.arcs {
            let place = MapSpot(latitude: arc.latitude, longitude: arc.longitude)
            guard arc.isStrong else {
                lines.append(MapLine(look: .thin, from: me, to: place))
                continue
            }
            lines.append(MapLine(look: .shade, from: me, to: place))
            lines.append(MapLine(look: arc.isDenied ? .blocked : arc.isMixed ? .mixed : .allowed, from: me, to: place))
        }
        // The lines the pills hang from. A selected pill keeps its line alone.
        let anyChosen = scene.pills.contains(where: \.isChosen)
        for pill in scene.pills where !anyChosen || pill.isChosen {
            lines.append(MapLine(look: pill.isChosen ? .chosen : .hanging, from: me, to: MapSpot(pill.coordinate)))
        }
        return lines
    }

    /// What MapKit draws of it. An arc over the edge of the world is two.
    @MainActor var parts: [DrawnLine] {
        let runs: [[CLLocationCoordinate2D]] =
            switch look {
            case .circle: [stride(from: -180.0, through: 180.0, by: 60.0).map { CLLocationCoordinate2D(latitude: from.latitude, longitude: $0) }]
            case .hanging, .chosen: [[from.coordinate, to.coordinate]]
            case .thin, .shade, .allowed, .mixed, .blocked: GeoArc.segments(from: from.coordinate, to: to.coordinate)
            }
        return runs.map { run in
            let line = DrawnLine(coordinates: run, count: run.count)
            line.look = look
            return line
        }
    }
}

/// A line as MapKit knows it.
final class DrawnLine: MKPolyline {
    fileprivate(set) var look = MapLine.Look.thin

    @MainActor var renderer: MKPolylineRenderer {
        switch look {
        case .circle: renderer(.white.opacity(0.35), width: 1, dash: [3, 4])
        case .thin: renderer(Theme.Map.arc.opacity(0.5), width: 1.4)
        case .shade: renderer(.black.opacity(0.35), width: 6)
        case .allowed: renderer(Theme.Map.allowed, width: 3)
        // Dashed as well as red, so a denial is not told by colour alone.
        case .blocked: renderer(Theme.Map.blocked, width: 3, cap: .round, dash: PinVerdict.blocked.arcDash)
        case .mixed: gradient([Theme.Map.allowed, .yellow, Theme.Map.blocked])
        case .hanging: renderer(Theme.Map.arc.opacity(0.55), width: 1.6)
        case .chosen: renderer(.accentColor.opacity(0.9), width: 2)
        }
    }
    @MainActor private func renderer(_ colour: Color, width: CGFloat, cap: CGLineCap = .butt, dash: [CGFloat] = []) -> MKPolylineRenderer {
        let renderer = MKPolylineRenderer(polyline: self)
        renderer.strokeColor = NSColor(colour)
        Self.stroke(renderer, width: width, cap: cap, dash: dash)
        return renderer
    }
    @MainActor private func gradient(_ colours: [Color]) -> MKPolylineRenderer {
        let renderer = MKGradientPolylineRenderer(polyline: self)
        renderer.setColors(colours.map { NSColor($0) }, locations: [0, 0.5, 1])
        Self.stroke(renderer, width: 3, cap: .round, dash: PinVerdict.mixed.arcDash)
        return renderer
    }
    @MainActor private static func stroke(_ renderer: MKPolylineRenderer, width: CGFloat, cap: CGLineCap, dash: [CGFloat]) {
        renderer.lineWidth = width
        renderer.lineCap = cap
        // As SwiftUI strokes the same lines on Home's picture. MapKit's own choice is a round join.
        renderer.lineJoin = .miter
        renderer.miterLimit = 10
        renderer.lineDashPattern = dash.isEmpty ? nil : dash.map { NSNumber(value: Double($0)) }
    }
}
