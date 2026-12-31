import SwiftUI
import MapKit
import PolicyWire

/// Everything the map draws, as one value. The numbers behind the map change with every poll, but seldom what is seen of them: the map is
/// given a new scene to draw only when this differs. MapKit makes every line and pin again for each update it gets, and renders for a while
/// after it.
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
    let pins: [Pin]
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

/// The MapKit map of a scene. Laid out again only for another scene or camera, not for each new number of the page around it.
struct MapCanvas: View, @preconcurrency Equatable {
    let scene: MapScene
    let isInteractive: Bool
    /// Where the camera is now. The binding alone compares as equal, whatever it holds.
    let camera: MapCameraPosition
    @Binding var position: MapCameraPosition
    let monitor: MonitorScreenModel
    /// What stands where once the camera rests.
    let rested: (MapCameraUpdateContext) -> Void

    static func == (a: MapCanvas, b: MapCanvas) -> Bool { a.scene == b.scene && a.isInteractive == b.isInteractive && a.camera == b.camera }

    var body: some View {
        Map(position: $position, interactionModes: isInteractive ? [.pan, .zoom] : []) {
            // Arctic circle, tropics, equator and Antarctic circle as thin dashed lines.
            ForEach(Self.tropics, id: \.self) { Tropic(latitude: $0) }
            ForEach(scene.arcs) { ArcLine(arc: $0, me: scene.me) }
            // The hanging pills, on the map itself so that they move with it exactly. A selected pill keeps its line alone.
            let anyChosen = scene.pills.contains(where: \.isChosen)
            ForEach(scene.pills) { pill in
                if !anyChosen || pill.isChosen {
                    MapPolyline(coordinates: [scene.me.coordinate, pill.coordinate.coordinate])
                        .stroke(pill.isChosen ? Color.accentColor.opacity(0.9) : Theme.Map.arc.opacity(0.55), lineWidth: pill.isChosen ? 2 : 1.6)
                }
                Annotation(pill.title, coordinate: pill.coordinate.coordinate, anchor: scene.pillsHangBelow ? .top : .bottom) {
                    MapPill(pill: pill, rounded: true, bits: scene.bits, monitor: monitor)
                }
                .annotationTitles(.hidden)
            }
            // Not on a map that is only a picture: with any annotation MapKit draws without end in a window laid out by Auto Layout, although
            // nothing changes. `StillPins` lays the same pins over it.
            if isInteractive {
                ForEach(scene.pins) { pin in
                    Annotation(pin.title, coordinate: pin.coordinate, anchor: .center) {
                        MapPin(pin: pin, geo: monitor.geo, isButton: true, bits: scene.bits)
                    }
                    .annotationTitles(.hidden)
                }
                // Last, so it stays on top of server pins nearby (with a server next door it was hidden under the pin).
                Annotation(scene.me.title, coordinate: scene.me.coordinate, anchor: .center) { MyPin(me: scene.me) }.annotationTitles(.hidden)
            }
        }
        .mapStyle(
            scene.isSatellite
                ? .hybrid(elevation: elevation, pointsOfInterest: .excludingAll) : .standard(elevation: elevation, emphasis: .automatic, pointsOfInterest: .all)
        )
        .mapControls {}
        .onMapCameraChange(frequency: isInteractive ? .onEnd : .continuous, rested)
        .accessibilityLabel("World map of connections")
    }
    private var elevation: MapStyle.Elevation { scene.showsRelief ? .realistic : .flat }
    static let tropics: [Double] = [66.56, 23.44, 0, -23.44, -66.56]
}

/// The pins of a map that is only a picture, laid over it. `point` says where a place is on the map.
struct StillPins: View {
    let scene: MapScene
    let geo: GeoMapModel
    let point: (CLLocationCoordinate2D) -> CGPoint
    var body: some View {
        ZStack {
            ForEach(scene.pins) { MapPin(pin: $0, geo: geo, isButton: false, bits: scene.bits).position(point($0.coordinate)) }
            MyPin(me: scene.me).position(point(scene.me.coordinate))
        }
    }

    /// Where a place is on a view of this size that shows this part of the world.
    static func projection(of rect: MKMapRect, on size: CGSize) -> ((CLLocationCoordinate2D) -> CGPoint)? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        return { coordinate in
            let p = MKMapPoint(coordinate)
            // The world repeats itself to the right and to the left.
            var x = (p.x - rect.minX).truncatingRemainder(dividingBy: MKMapRect.world.width)
            if x < 0 { x += MKMapRect.world.width }
            return CGPoint(x: x / rect.width * size.width, y: (p.y - rect.minY) / rect.height * size.height)
        }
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

private struct Tropic: MapContent {
    let latitude: Double
    var body: some MapContent {
        MapPolyline(coordinates: stride(from: -180.0, through: 180.0, by: 60.0).map { CLLocationCoordinate2D(latitude: latitude, longitude: $0) })
            .stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
    }
}

private struct ArcLine: MapContent {
    let arc: MapScene.Arc
    let me: MyLocation
    var body: some MapContent {
        let segments = GeoArc.segments(from: me.coordinate, to: CLLocationCoordinate2D(latitude: arc.latitude, longitude: arc.longitude))
        ForEach(Array(segments.enumerated()), id: \.offset) { _, points in
            if arc.isStrong {
                MapPolyline(coordinates: points).stroke(Color.black.opacity(0.35), lineWidth: 6)
                // Dashed as well as red, so a denial is not told by colour alone.
                if arc.isDenied {
                    MapPolyline(coordinates: points).stroke(
                        Theme.Map.blocked, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: PinVerdict.blocked.arcDash))
                } else if arc.isMixed {
                    MapPolyline(coordinates: points).stroke(
                        Gradient(colors: [Theme.Map.allowed, .yellow, Theme.Map.blocked]),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: PinVerdict.mixed.arcDash))
                } else {
                    MapPolyline(coordinates: points).stroke(Theme.Map.allowed, lineWidth: 3)
                }
            } else {
                MapPolyline(coordinates: points).stroke(Theme.Map.arc.opacity(0.5), lineWidth: 1.4)
            }
        }
    }
}

/// My Location: a round dark-blue pin with a laptop and a light ring, without a caption, as in the reference. Where it
/// was found (set by hand, or the time zone) is in the tooltip; setting it by hand is in the map menu.
struct MyPin: View {
    let me: MyLocation
    var body: some View {
        Image(systemName: "laptopcomputer").font(.system(size: Theme.FontSize.pt15, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 36, height: 36).background(Theme.Map.me, in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 2.5)).shadow(color: .black.opacity(0.4), radius: 3)
            .help(me.title + (me.city.isEmpty ? "" : ": " + me.city) + "\n" + sourceHelp)
            .readsAs(me.title + (me.city.isEmpty ? "" : ": " + me.city))
    }
    private var sourceHelp: String {
        me.approximate ? tr("Worked out from the time zone. Set it in the map menu.") : tr("Set by hand in the map menu.")
    }
}

/// A light disc with a blue ring, a little larger with more traffic. The ring turns orange or red when connections were denied, and a symbol on
/// the disc says the same without colour. In the preview it is no button, so that the keyboard cannot reach it.
struct MapPin: View {
    let pin: MapScene.Pin
    let geo: GeoMapModel
    let isButton: Bool
    let bits: Bool
    var body: some View {
        if isButton {
            Button {
                geo.toggle(pin.id, extend: NSEvent.modifierFlags.contains(.command))
            } label: {
                face
            }
            // Not in the Tab order: from an annotation of MapKit the keyboard and VoiceOver did not get out again. The inspector lists the same places.
            .buttonStyle(.plain).focusable(false)
            .modifier(PlaceWords(id: pin.id, geo: geo, bits: bits))
            .accessibilityAddTraits(pin.isChosen ? .isSelected : [])
        } else {
            face
        }
    }
    private var face: some View {
        let r = pin.radius
        let ring: Color = pin.verdict == .blocked ? Theme.denyFill : pin.verdict == .mixed ? Theme.askFill : Theme.Map.ring
        return ZStack {
            Circle().fill(ring.opacity(0.35)).frame(width: r * 2 + 6, height: r * 2 + 6)
            Circle().fill(Theme.Map.disc).frame(width: r * 2, height: r * 2)
            Circle().strokeBorder(pin.isChosen ? Color.white : ring, lineWidth: pin.isChosen ? 3.5 : 3).frame(width: r * 2 + 1, height: r * 2 + 1)
            if let symbol = pin.verdict.symbol { Image(systemName: symbol).font(.system(size: r, weight: .heavy)).foregroundStyle(ring) }
        }
        .shadow(color: .black.opacity(0.35), radius: 3)
        .modifier(PinName(text: pin.caption, side: pin.name, radius: r))
        .opacity(pin.isFaded ? 0.5 : 1)
    }
}

/// The tooltip of a place and what a screen reader says. They hold the latest numbers, so they alone are made again with each poll.
private struct PlaceWords: ViewModifier {
    let id: String
    let geo: GeoMapModel
    let bits: Bool
    func body(content: Content) -> some View {
        let place = geo.place(id)
        let bytes = ByteFormat.string(place?.bytes ?? 0, bits: bits)
        content.help(Text(verbatim: place.map { GeoPlaceText.help($0, bytes: bytes) } ?? ""))
            .accessibilityLabel(Text(verbatim: place.map { GeoPlaceText.accessibilityLabel($0, bytes: bytes) } ?? ""))
    }
}

/// How the pills hang from My Location: below it when there is room, else above, and never so far that the last one ends under Apple's logo.
struct PillDock: Equatable {
    let isBelow: Bool
    /// From one pill to the next, in map points.
    let step: Double

    private static let pill: Double = 28
    private static let gap: Double = 6
    /// The strip at the bottom of the map that holds Apple's logo and the legal link.
    private static let logo: Double = 30

    /// `y` is My Location, `rect` what the map shows on `height` points of the screen.
    init(at y: Double, in rect: MKMapRect, count: Int, height: Double) {
        let point = rect.height / max(height, 1)
        let below = rect.maxY - y - (Self.pill + Self.logo) * point
        let above = y - rect.minY - (Self.pill + Self.gap) * point
        isBelow = below >= rect.height * 0.2 || below >= above
        let widest = rect.height * 0.12
        step = min(widest, max((Self.pill + Self.gap) * point, (isBelow ? below : above) / Double(max(count, 1))))
    }
}

struct MapPill: View {
    let pill: MapScene.Pill
    let rounded: Bool
    let bits: Bool
    let monitor: MonitorScreenModel
    /// Read here, so that only this pill is made again when it changes.
    private var count: Int { pill.id == MapScene.Pill.relayID ? monitor.privateRelayCount : monitor.geo.place(pill.id)?.connections ?? 0 }
    private var help: String {
        if pill.id == MapScene.Pill.relayID {
            return tr("Connections through iCloud Private Relay. Where they really go is hidden from this Mac. Click to list only them.")
        }
        return monitor.geo.place(pill.id).map { GeoPlaceText.help($0, bytes: ByteFormat.string($0.bytes, bits: bits)) } ?? ""
    }
    private var spoken: String {
        guard pill.id != MapScene.Pill.relayID, let place = monitor.geo.place(pill.id) else {
            return pill.title + ", " + tr("%lld connections", count: count)
        }
        return GeoPlaceText.accessibilityLabel(place, bytes: ByteFormat.string(place.bytes, bits: bits))
    }
    private func pick() {
        if pill.id == MapScene.Pill.relayID {
            monitor.onlyPrivateRelay.toggle()
        } else {
            monitor.geo.toggle(pill.id, extend: NSEvent.modifierFlags.contains(.command))
        }
    }
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: rounded ? Theme.Radius.pt12 : 0, bottomLeadingRadius: rounded ? Theme.Radius.pt12 : 0,
            bottomTrailingRadius: Theme.Radius.pt12, topTrailingRadius: Theme.Radius.pt12)
    }
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 5) {
                if let symbol = pill.symbol { Image(systemName: symbol).font(.caption) }
                Text(verbatim: pill.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text("\(count)").font(.caption.monospacedDigit()).opacity(0.75)
            }
            .foregroundStyle(.white).padding(.horizontal, rounded ? Theme.Spacing.pt12 : 0).padding(.leading, rounded ? 0 : Theme.Spacing.pt8)
            .padding(.trailing, rounded ? 0 : Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt4)
            .background(pill.isChosen ? Color.accentColor : (pill.isDenied ? Theme.denyFill : Theme.Map.pill), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(rounded ? 0.25 : 0)))
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1).fixedSize()
        }.buttonStyle(.plain).focusable(false)
            .help(help).accessibilityLabel(Text(verbatim: spoken)).accessibilityAddTraits(pill.isChosen ? .isSelected : [])
    }
}

/// The name beside a pin, on the side where there is room for it.
struct PinName: ViewModifier {
    let text: String
    let side: GeoLabelLayout.Side?
    let radius: CGFloat
    /// How much room a name needs, with its pill.
    static func size(_ text: String, style: NSFont.TextStyle) -> CGSize {
        let font = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize, weight: .semibold)
        let size = (text as NSString).size(withAttributes: [.font: font])
        return CGSize(width: ceil(size.width) + 2 * Theme.Spacing.pt9, height: ceil(size.height) + 2 * Theme.Spacing.pt3)
    }
    func body(content: Content) -> some View {
        content
            .overlay {
                if let side {
                    let away = GeoLabelLayout.offset(of: Self.size(text, style: .caption1), radius: radius, side: side)
                    name.offset(away).transition(.opacity)
                }
            }
            .motion(.quick, value: side)
    }
    private var name: some View {
        Text(verbatim: text).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            .padding(.horizontal, Theme.Spacing.pt9).padding(.vertical, Theme.Spacing.pt3)
            .background(Theme.Map.pill, in: Capsule()).overlay(Capsule().strokeBorder(Color.white.opacity(0.25)))
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}
