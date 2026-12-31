import SwiftUI
import MapKit
import PolicyWire

/// Everything the map draws, as one value. The numbers behind the map change with every poll, but seldom what is seen of them: the map is
/// given something to draw only when this differs. MapKit renders for a while after every change.
struct MapScene: Equatable {
    /// A line from My Location to a place. The thick ones are the places that matter right now.
    struct Arc: Identifiable, Equatable {
        let id: String
        let latitude: Double, longitude: Double
        let isStrong: Bool, isDenied: Bool, isMixed: Bool
        init?(to place: GeoMarker, isStrong: Bool) {
            guard let latitude = place.latitude, let longitude = place.longitude else { return nil }
            id = (isStrong ? "strong:" : "thin:") + place.id
            self.latitude = latitude
            self.longitude = longitude
            self.isStrong = isStrong
            // The thin lines look the same whatever happened there.
            isDenied = isStrong && place.onlyDenied
            isMixed = isStrong && place.denied > 0 && place.allowed > 0
        }
    }
    struct Pin: Identifiable, Equatable {
        let id: String, title: String, caption: String
        let latitude: Double, longitude: Double
        let radius: CGFloat
        let verdict: PinVerdict
        let isChosen: Bool, isFaded: Bool
        /// Where the name stands, for a pin that shows it.
        let name: GeoLabelLayout.Side?
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
        init?(_ place: GeoMarker, radius: CGFloat, isChosen: Bool, isFaded: Bool, name: GeoLabelLayout.Side?) {
            guard let latitude = place.latitude, let longitude = place.longitude else { return nil }
            id = place.id
            title = place.title
            caption = GeoPlaceText.pillCaption(place)
            self.latitude = latitude
            self.longitude = longitude
            self.radius = radius
            verdict = PinVerdict(denied: place.denied, allowed: place.allowed, onlyDenied: place.onlyDenied)
            self.isChosen = isChosen
            self.isFaded = isFaded
            self.name = name
        }
    }
    /// A place without coordinates (Local Network, Unknown Location) or Private Relay, as a pill that selects like a pin. How many connections it
    /// has is not part of the scene: every lookup on the local network counts one more, and the whole map was drawn again for each.
    struct Pill: Identifiable, Equatable {
        static let relayID = "relay"
        let id: String, title: String, symbol: String?, isChosen: Bool, isDenied: Bool
        let coordinate: MyLocation
    }

    let me: MyLocation
    let arcs: [Arc]
    var pins: [Pin]
    let pills: [Pill]
    /// The pills hang below My Location, else they stand above it.
    let pillsHangBelow: Bool
    let isSatellite: Bool
    /// The terrain relief is drawn when zoomed in.
    let showsRelief: Bool
    /// The width covered on the right. Nothing drawn depends on it, but what the camera says when it rests is judged by it.
    let trailingInset: CGFloat
    let bits: Bool

    /// The arcs for what matters right now: a thin pale one to every place (up to 150), and on top of them the thick ones.
    static func arcs(_ focus: GeoMapFocus) -> [Arc] {
        // All thin lines look alike, so their order says nothing: sorted by name, two places that change ranks draw nothing new.
        focus.thinTargets.compactMap { Arc(to: $0, isStrong: false) }.sorted { $0.id < $1.id } + focus.strongTargets.compactMap { Arc(to: $0, isStrong: true) }
    }
    /// The radius of a pin, in half points: with every byte counted, all pins grew and shrank a little with every poll.
    static func radius(_ place: GeoMarker, maximum: UInt64) -> CGFloat {
        (GeoMapModel.radius(bytes: place.bytes, maximum: maximum, smallest: 7, largest: 14) * 2).rounded() / 2
    }
}

/// A picture of the map and what it shows.
struct StillMapPicture {
    let request: StillMapRequest
    let image: CGImage
}
/// Whose map it is, and the way to its legal notices. A live map shows both in this corner and its picture does not, so they are put there
/// again, in the same size and place.
struct AppleMapsMark: View {
    static let legal = URL(string: "https://www.apple.com/legal/internet-services/maps/")!
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(verbatim: "\u{F8FF}Maps").font(.system(size: Theme.FontSize.pt16, weight: .semibold)).tracking(-0.4).foregroundStyle(.white)
                .accessibilityLabel(Text(verbatim: "Apple Maps"))
            Link(destination: Self.legal) { Text("Legal").font(.system(size: Theme.FontSize.pt9, weight: .semibold)).underline() }
                .foregroundStyle(.white.opacity(0.6)).help("Legal notices of Apple Maps").accessibilityLabel("Legal notices of Apple Maps")
        }
        .padding(.leading, Theme.Spacing.pt10).padding(.bottom, Theme.Spacing.pt7)
    }
}

/// The lines of a map that is only a picture, as the live map draws them: the circles of latitude and the arcs.
struct StillLines: View {
    let scene: MapScene
    let point: (CLLocationCoordinate2D) -> CGPoint
    var body: some View {
        Canvas { context, size in
            for latitude in MapCanvas.tropics {
                let y = point(CLLocationCoordinate2D(latitude: latitude, longitude: 0)).y
                let line = Path { $0.addLines([CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y)]) }
                context.stroke(line, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
            // The world is this wide here: a step of half of it is the seam of the world and not a line across it.
            let west = point(CLLocationCoordinate2D(latitude: 0, longitude: 0)).x
            let east = point(CLLocationCoordinate2D(latitude: 0, longitude: 1)).x
            let world = abs(east - west) * 360
            for arc in scene.arcs {
                let target = CLLocationCoordinate2D(latitude: arc.latitude, longitude: arc.longitude)
                for segment in GeoArc.segments(from: scene.me.coordinate, to: target) {
                    for points in Self.pieces(segment.map(point), world: world) { draw(arc, Path { $0.addLines(points) }, points, in: context) }
                }
            }
        }
    }
    private func draw(_ arc: MapScene.Arc, _ line: Path, _ points: [CGPoint], in context: GraphicsContext) {
        guard arc.isStrong else { return context.stroke(line, with: .color(Theme.Map.arc.opacity(0.5)), lineWidth: 1.4) }
        context.stroke(line, with: .color(.black.opacity(0.35)), lineWidth: 6)
        if arc.isDenied {
            context.stroke(line, with: .color(Theme.Map.blocked), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: PinVerdict.blocked.arcDash))
        } else if arc.isMixed, let start = points.first, let end = points.last {
            let colours = Gradient(colors: [Theme.Map.allowed, .yellow, Theme.Map.blocked])
            context.stroke(
                line, with: .linearGradient(colours, startPoint: start, endPoint: end),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: PinVerdict.mixed.arcDash))
        } else {
            context.stroke(line, with: .color(Theme.Map.allowed), lineWidth: 3)
        }
    }
    /// The points in runs that do not jump from one edge of the world to the other.
    nonisolated static func pieces(_ points: [CGPoint], world: CGFloat) -> [[CGPoint]] {
        var pieces: [[CGPoint]] = []
        for point in points {
            if let last = pieces.last?.last, abs(point.x - last.x) < world / 2 { pieces[pieces.count - 1].append(point) } else { pieces.append([point]) }
        }
        return pieces.filter { $0.count > 1 }
    }
}
