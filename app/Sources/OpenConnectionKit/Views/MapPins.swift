import SwiftUI
import MapKit
import PolicyWire

/// What the live map shows at this moment. It changes with every frame of a flight, so only the pins read it: the page and the map's lines have
/// nothing to do meanwhile.
@MainActor @Observable final class LiveCamera {
    private(set) var rect = MKMapRect.null
    /// The size of the map when it showed that. Taken together, or the pins would jump for a moment while the window changes its size.
    @ObservationIgnored private(set) var size = CGSize.zero
    /// What lies on the map now.
    @ObservationIgnored var scene: MapScene?
    /// The map itself, for the scrolls and pinches it does not get on its own.
    @ObservationIgnored weak var view: MKMapView?

    func show(_ new: MKMapRect, on newSize: CGSize) {
        guard !MKMapRectEqualToRect(new, rect) || newSize != size else { return }
        size = newSize
        // The map is there already. Pins that glided after it would lie beside their places.
        Motion.still { rect = new }
    }
    /// Where a place is on the map, or nil before MapKit has shown anything.
    var projection: ((CLLocationCoordinate2D) -> CGPoint)? { StillPins.projection(of: rect, on: size) }
    /// Whether a pin, a pill or My Location lies under this point, and no inspector over them.
    func hasMark(at point: CGPoint) -> Bool {
        guard let scene, let projection, point.x < size.width - scene.trailingInset else { return false }
        return !MapHands.isEmpty(point, between: scene.marks(projection) + [scene.myMark(projection)])
    }
}

extension MapScene {
    /// The parts of the map that the pins, their names and the pills take. A click there is theirs.
    @MainActor func marks(_ point: (CLLocationCoordinate2D) -> CGPoint) -> [CGRect] {
        var marks = pins.map { CGRect.square(around: point($0.coordinate), half: $0.radius + 6) }
        for pin in pins {
            guard let side = pin.name else { continue }
            let label = PinName.size(pin.caption, style: .caption1)
            marks.append(GeoLabelLayout.frame(of: GeoLabelLayout.Pin(id: pin.id, centre: point(pin.coordinate), radius: pin.radius, label: label), side: side))
        }
        return marks + pills.map { pillMark($0, count: "0000", point) }
    }
    /// My Location, which is picked up by a click.
    func myMark(_ point: (CLLocationCoordinate2D) -> CGPoint) -> CGRect { .square(around: point(me.coordinate), half: 20) }
    /// Where a hanging pill is, with room for a count this long.
    @MainActor func pillMark(_ pill: Pill, count: String, _ point: (CLLocationCoordinate2D) -> CGPoint) -> CGRect {
        let at = point(pill.coordinate.coordinate)
        let width = PinName.size(pill.title + " " + count, style: .callout).width + 28
        return CGRect(x: at.x - width / 2, y: pillsHangBelow ? at.y : at.y - 28, width: width, height: 28)
    }
}
extension CGRect {
    static func square(around centre: CGPoint, half: CGFloat) -> CGRect { CGRect(x: centre.x - half, y: centre.y - half, width: 2 * half, height: 2 * half) }
}

/// The pins and pills over the live map. They follow the camera frame by frame.
struct LivePins: View, @preconcurrency Equatable {
    let scene: MapScene
    let camera: LiveCamera
    let isInteractive: Bool
    let monitor: MonitorScreenModel
    static func == (a: LivePins, b: LivePins) -> Bool { a.scene == b.scene && a.isInteractive == b.isInteractive }

    var body: some View {
        ZStack {
            if let point = camera.projection {
                StillPins(scene: scene, monitor: monitor, isInteractive: isInteractive, size: camera.size, point: point)
                    .clipShape(ClearOfCredit(isCut: hasMarkOnCredit(point)))
            }
        }
        .onChange(of: scene, initial: true) { camera.scene = scene }
        // One group beside the map, or a screen reader meets the places between the map's own controls.
        .accessibilityElement(children: .contain).accessibilityLabel("Places")
    }
    /// Whether something would be drawn over Apple's logo. Most of the time nothing is, and a plain rectangle costs nothing to cut out.
    private func hasMarkOnCredit(_ point: (CLLocationCoordinate2D) -> CGPoint) -> Bool {
        let credit = AppleMapsCredit.strip(on: camera.size)
        return (scene.marks(point) + [scene.myMark(point)]).contains(where: credit.intersects)
    }
}

/// What Apple asks for on its map: its logo and the link to the legal notices, at the bottom on the left.
enum AppleMapsCredit {
    /// The strip that holds both.
    static let height: Double = 30
    /// Measured on MapKit's own labels. The German words for "Legal" are longer.
    private static var width: Double { Bundle.main.preferredLocalizations.first?.hasPrefix("de") == true ? 192 : 105 }
    static func strip(on size: CGSize) -> CGRect { CGRect(x: 0, y: size.height - height, width: width, height: height) }
}
/// The whole map but for Apple's logo and the legal link, which no pin may cover.
private struct ClearOfCredit: Shape {
    let isCut: Bool
    func path(in rect: CGRect) -> Path {
        guard isCut else { return Path(rect) }
        return Path(rect).subtracting(Path(AppleMapsCredit.strip(on: rect.size)))
    }
}

/// The pins of a map, laid over it. `point` says where a place is on the map. On a map that is only a picture they are pictures as well.
struct StillPins: View {
    let scene: MapScene
    let monitor: MonitorScreenModel
    let isInteractive: Bool
    let size: CGSize
    let point: (CLLocationCoordinate2D) -> CGPoint
    /// A name may reach this far into the map from a pin outside of it.
    private static let reach: CGFloat = 200

    var body: some View {
        let seen = CGRect(origin: .zero, size: size).insetBy(dx: -Self.reach, dy: -Self.reach)
        let credit = AppleMapsCredit.strip(on: size)
        ZStack {
            ForEach(scene.pins) { pin in
                let at = point(pin.coordinate)
                if seen.contains(at) {
                    MapPin(pin: pin, geo: monitor.geo, isButton: isInteractive, bits: scene.bits).equatable().position(at)
                        .allowsHitTesting(!credit.contains(at))
                }
            }
            // Over the pins, as they are wider and hang where they must.
            ForEach(scene.pills) { pill in
                let at = point(pill.coordinate.coordinate)
                if seen.contains(at) {
                    // From a frame without a size it hangs down from its place, or stands on it, in the middle.
                    MapPill(pill: pill, rounded: true, bits: scene.bits, monitor: monitor).equatable()
                        .frame(width: 0, height: 0, alignment: scene.pillsHangBelow ? .top : .bottom).position(at)
                }
            }
            // Last, so it stays on top of server pins nearby (with a server next door it was hidden under the pin).
            MyPin(me: scene.me).position(point(scene.me.coordinate)).allowsHitTesting(!credit.contains(point(scene.me.coordinate)))
        }
        .frame(width: size.width, height: size.height)
    }

    /// Where a place is on a view of this size that shows this part of the world.
    static func projection(of rect: MKMapRect, on size: CGSize) -> ((CLLocationCoordinate2D) -> CGPoint)? {
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
        let world = MKMapRect.world.width
        return { coordinate in
            let p = MKMapPoint(coordinate)
            // The world repeats itself to the right and to the left. The copy nearest to the middle counts, so a pin half over an edge stays there.
            let away = (p.x - rect.midX).remainder(dividingBy: world)
            return CGPoint(x: (away / rect.width + 0.5) * size.width, y: (p.y - rect.minY) / rect.height * size.height)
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
///
/// Compared by what it shows: while the camera flies only the place of a pin changes.
struct MapPin: View, @preconcurrency Equatable {
    let pin: MapScene.Pin
    let geo: GeoMapModel
    let isButton: Bool
    let bits: Bool
    static func == (a: MapPin, b: MapPin) -> Bool { a.pin == b.pin && a.isButton == b.isButton && a.bits == b.bits }

    var body: some View {
        if isButton {
            Button {
                geo.toggle(pin.id, extend: NSEvent.modifierFlags.contains(.command))
            } label: {
                face
            }
            // Not in the Tab order, where every pin was a stop. The inspector lists the same places.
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

/// The name beside a pin, on the side where there is room for it.
struct PinName: ViewModifier {
    let text: String
    let side: GeoLabelLayout.Side?
    let radius: CGFloat
    private struct Words: Hashable { let text: String, fontSize: CGFloat }
    /// The names measured so far. The same few dozen are asked for with every poll.
    private static var measured: [Words: CGSize] = [:]
    private static let measuredAtMost = 300
    /// How much room a name needs, with its pill.
    static func size(_ text: String, style: NSFont.TextStyle) -> CGSize {
        let words = Words(text: text, fontSize: NSFont.preferredFont(forTextStyle: style).pointSize)
        if let known = measured[words] { return known }
        let text = (words.text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: words.fontSize, weight: .semibold)])
        let size = CGSize(width: ceil(text.width) + 2 * Theme.Spacing.pt9, height: ceil(text.height) + 2 * Theme.Spacing.pt3)
        if measured.count >= measuredAtMost { measured = [:] }
        measured[words] = size
        return size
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
