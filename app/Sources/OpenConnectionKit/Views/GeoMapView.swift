import SwiftUI
import MapKit
import PolicyWire

extension MyLocation {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

extension MapLook {
    var title: LocalizedStringKey {
        switch self {
        case .map: "Map"
        case .satellite: "Satellite"
        case .plot: "Plot"
        }
    }
    var symbol: String {
        switch self {
        case .map: "map.fill"
        case .satellite: "globe.europe.africa.fill"
        case .plot: "square.grid.3x3"
        }
    }
}

/// Great-circle arcs for the map.
enum GeoArc {
    /// Points along the great circle from `a` to `b`, raised a little towards the north so that short links read as arcs too.
    /// A link that crosses the antimeridian comes back as two pieces, so the line does not run across the whole map.
    static func segments(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D, lift: Double = 0.12) -> [[CLLocationCoordinate2D]] {
        let (la1, lo1, la2, lo2) = (a.latitude.radians, a.longitude.radians, b.latitude.radians, b.longitude.radians)
        let cosD = sin(la1) * sin(la2) + cos(la1) * cos(la2) * cos(lo2 - lo1)
        let d = acos(max(-1, min(1, cosD)))
        guard d > 1e-4 else { return [] }
        guard d < Double.pi - 1e-3 else { return [[a, b]] }
        let steps = max(8, min(72, Int(d * 45)))
        var pieces: [[CLLocationCoordinate2D]] = [[]]
        var previousLongitude: Double?
        for i in 0...steps {
            let f = Double(i) / Double(steps)
            let k1 = sin((1 - f) * d) / sin(d)
            let k2 = sin(f * d) / sin(d)
            let x = k1 * cos(la1) * cos(lo1) + k2 * cos(la2) * cos(lo2)
            let y = k1 * cos(la1) * sin(lo1) + k2 * cos(la2) * sin(lo2)
            let z = k1 * sin(la1) + k2 * sin(la2)
            let lat = max(-80, min(80, atan2(z, (x * x + y * y).squareRoot()).degrees + sin(Double.pi * f) * d.degrees * lift))
            let lon = atan2(y, x).degrees
            if let previousLongitude, abs(lon - previousLongitude) > 180 { pieces.append([]) }
            pieces[pieces.count - 1].append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            previousLongitude = lon
        }
        return pieces.filter { $0.count > 1 }
    }
}
private extension Double {
    var radians: Double { self * .pi / 180 }
    var degrees: Double { self * 180 / .pi }
}

/// The map of the Network Monitor: a MapKit map over the whole centre column, with one pin per server place (ring sized by
/// traffic, tinted by verdict), arcs from My Location, city pills and zoom buttons. Selecting a row flies the camera to that
/// row's servers, down to the street for a domain or a host, as in the reference.
///
/// Compared by what it is given: the page around it is made again for every new number in its list, which is nothing to the map.
struct GeoMapView: View, @preconcurrency Equatable {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(SettingsStore.self) private var settingsStore
    /// Places of the row selected in the connection list. Their arcs are drawn and the other pins fade.
    var highlighted: Set<PlaceKey> = []
    /// The selected row is a domain, host or address rather than a program: the camera goes closer.
    var closeUp = false
    /// Width covered on the right by the floating inspector. The camera frames places in the part left uncovered.
    var trailingInset: CGFloat = 0
    /// A small picture of the map for another screen: no controls, no hands on it, and only the attribution the location data's licence asks for.
    var preview = false
    /// A click anywhere on the preview, but not on the links that Apple and the licence ask for.
    var clicked: () -> Void = {}
    /// A click on the empty map: one level up.
    var backOut: (() -> Void)?
    /// My Location is being dragged. `movedFrom` holds what it was before each move, for "Undo".
    @State private var movingMe = false
    @State private var movedFrom: [AppSettings.ManualLocation?] = []
    private var geo: GeoMapModel { monitor.geo }
    private var bits: Bool { settingsStore.settings.controlCenter.rateUnit == .bits }

    /// Home's small map is always the plain one.
    private var look: MapLook { preview ? .map : monitor.mapLook }
    @State private var position: MapCameraPosition = .region(GeoMapView.world)
    @State private var visibleRegion = GeoMapView.world
    /// What the camera shows once it rests. The names of the places are laid out for it, so they move aside after a zoom and not during it.
    @State private var visibleRect: MKMapRect?
    /// What it shows now, also on its way. Only the pins read it.
    @State private var camera = LiveCamera()
    /// Where the hanging pills sit: this far apart (map points) below or above My Location. Worked out when the camera is framed
    /// and kept while it is moved by hand, so the pills stay put on the map like everything else on it.
    @State private var dockStep = MKMapRect.world.height / 14
    @State private var dockBelow = true
    /// False when the camera has left My Location: the pills then sit at the map's left edge so they can still be clicked.
    @State private var meOnScreen = true
    /// Set by a hand on the map and by the zoom buttons, and cleared by `fit`, so that the camera, once moved by hand, stays where it was put.
    @State private var movedByHand = false
    @State private var size = CGSize(width: 800, height: 600)
    /// The camera is first framed once the real size is known; framing for the placeholder size put places under the inspector.
    @State private var sized = false
    /// The map is made when its size and its places are known, or soon after without them. Made earlier it opened on the whole world and then
    /// went to the places: MapKit loaded the pictures of both, and the memory of the app stood at hundreds of megabytes for that moment.
    @State private var begun = false
    /// Has the picture that stands for the map in the preview.
    @State private var stills = StillMapKeeper()
    private static let placesTakeAtMost: TimeInterval = 1.5
    /// Set by hand in the map menu, else the time zone (see `MyLocationProvider`).
    private var me: MyLocation {
        let f = monitor.here.fix
        return MyLocation(latitude: f.latitude, longitude: f.longitude, city: f.name, approximate: f.source == .timeZone)
    }
    @State private var searchingPlace = false
    /// The map view exists only while its window is open. SwiftUI keeps the content of a closed window, and giving up the map frees about
    /// 70 MB, which counts for an app that sits in the menu bar all day.
    @State private var onScreen = true
    static let world = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 25, longitude: 10), span: MKCoordinateSpan(latitudeDelta: 130, longitudeDelta: 300))

    static func == (a: GeoMapView, b: GeoMapView) -> Bool {
        a.highlighted == b.highlighted && a.closeUp == b.closeUp && a.trailingInset == b.trailingInset && a.preview == b.preview
    }

    // MARK: what is drawn

    /// Which places matter right now, and which get arcs and pills (see `GeoMapFocus`). It goes through all places, so `body` asks once and
    /// hands it on.
    private var mapFocus: GeoMapFocus { GeoMapFocus(placed: geo.placed, highlighted: highlighted, selection: geo.selection, closeUp: closeUp) }
    /// Everything the camera follows, as one value. A click on a row changes several of them at once, and one flight per change stopped the
    /// first flight halfway, with the place cut off at the edge.
    private struct CameraKey: Equatable {
        let focus: String
        var places: String
        let inset: CGFloat
        let me: MyLocation
        var withoutPlaces: CameraKey {
            var key = self
            key.places = ""
            return key
        }
    }
    private func cameraKey(_ focus: GeoMapFocus) -> CameraKey {
        CameraKey(focus: focus.focusKey, places: focus.placesKey, inset: trailingInset, me: me)
    }
    /// Places that cannot be drawn (local network, unknown), docked at the left edge of the map.
    private var docked: [GeoMarker] { geo.unplaced }
    /// Whether anything goes through Private Relay. Kept here by `RelayReader`, see there.
    @State private var hasRelay = false

    // MARK: body

    var body: some View {
        let focus = mapFocus
        VStack(spacing: 0) {
            surface(focus)
                .overlay(alignment: .bottomTrailing) {
                    if look != .plot && !preview {
                        zoomButtons.onePart().padding(.trailing, Theme.Spacing.pt12 + trailingInset).padding(.bottom, Theme.Spacing.pt34)
                    }
                }
                .overlay(alignment: .bottomLeading) { if look == .plot { dockedPills.padding(.bottom, Theme.Spacing.pt10) } }
                .onGeometryChange(for: CGSize.self) {
                    $0.size
                } action: {
                    measured($0)
                }
                .environment(\.colorScheme, .dark)
                .clipShape(RoundedRectangle(cornerRadius: preview ? Theme.Radius.pt14 : 0))
                // The preview is a picture whose pins lead nowhere, so neither pointer nor screen reader finds them.
                .allowsHitTesting(!preview).accessibilityHidden(preview).overlay { if preview { previewCover } }
            if preview { attribution.padding(Theme.Spacing.pt5) } else { footer }
        }
        .onChange(of: cameraKey(focus)) { old, new in
            // Places that come and go with the traffic do not take the camera from a person who moved it by hand. While My Location is in the
            // hand the camera holds still.
            if movingMe { return }
            if old.withoutPlaces != new.withoutPlaces || !movedByHand { fit() }
        }
        .onChange(of: monitor.myLocation) { _, _ in monitor.here.refresh() }
        .background { WindowOpenReader(isOpen: $onScreen) }
        .background { if !preview { RelayReader(hasRelay: $hasRelay) } }
        .onAppear { monitor.here.refresh() }
        .onChange(of: geo.summary == nil) { begin() }
        .task {
            try? await monitor.feed.clock.sleep(for: Self.placesTakeAtMost)
            begin(withoutPlaces: true)
        }
        .sheet(isPresented: $searchingPlace) { PlaceSearchSheet { monitor.myLocation = $0 } }
    }

    /// The map, its picture or the plot, with what lies straight on it.
    private func surface(_ focus: GeoMapFocus) -> some View {
        ZStack(alignment: .topLeading) {
            if look == .plot {
                plot(focus)
            } else if onScreen && begun {
                if preview && !stills.needsLiveMap { picture(focus) } else { map(focus) }
            } else {
                Color.black
            }
            if movingMe, let point = pointOfMe {
                MapLocationMover(at: point, me: me, canUndo: !movedFrom.isEmpty, drop: moveMe, undo: undoMove, done: { movingMe = false })
            }
            if !preview && !movingMe { lookMenu.padding(Theme.Spacing.pt10) }
        }
    }

    private func measured(_ new: CGSize) {
        let isResized = sized && new != size
        size = new
        // What was framed for the size before lies under the inspector in a narrower map.
        if isResized, !movedByHand { fit(flying: false) }
        guard !sized else { return }
        sized = true
        begin()
    }
    private func begin(withoutPlaces: Bool = false) {
        guard !begun, sized, withoutPlaces || geo.summary != nil else { return }
        begun = true
        // The page opens with the places already in view, or as a person left it. Only later changes are flights.
        if !preview, let last = monitor.camera {
            movedByHand = true
            position = .rect(MKMapRect(x: last.x, y: last.y, width: last.width, height: last.height))
        } else {
            fit(flying: false)
        }
    }

    /// The centre of the part of the map the inspector does not cover.
    private var openCentre: CLLocationCoordinate2D {
        var c = visibleRegion.center
        if size.width > 0 { c.longitude -= visibleRegion.span.longitudeDelta * Double(trailingInset / 2 / size.width) }
        return c
    }
    @ViewBuilder private var locationItems: some View {
        Button("Move My Location Pin") { startMoving() }
        Button("Set My Location to the Map Centre") { setMe(openCentre) }
        Button("Search for My Location…") { searchingPlace = true }
        Button("Use the Time Zone") {
            monitor.myLocation = nil
            monitor.here.refresh()
        }
        .help("Places this Mac in the city of its time zone. Nothing is looked up on the network.")
    }

    /// Places without coordinates (Local Network, Unknown Location) and Private Relay, as pills that select like a pin.
    private var dockItems: [MapScene.Pill] {
        guard !preview else { return [] }
        var items: [MapScene.Pill] = []
        func add(_ id: String, _ title: String, symbol: String? = nil, isChosen: Bool, isDenied: Bool) {
            let c = dockCoordinate(items.count)
            items.append(
                MapScene.Pill(
                    id: id, title: title, symbol: symbol, isChosen: isChosen, isDenied: isDenied,
                    coordinate: MyLocation(latitude: c.latitude, longitude: c.longitude, city: "")))
        }
        if hasRelay || monitor.onlyPrivateRelay {
            add(
                MapScene.Pill.relayID, tr("Private Relay"), symbol: "lock.icloud.fill", isChosen: monitor.onlyPrivateRelay, isDenied: false)
        }
        for m in docked { add(m.id, m.title, isChosen: geo.selection.contains(m.id), isDenied: m.onlyDenied) }
        return items
    }
    /// The place of hanging pill `index` on the map, straight below (or above) My Location.
    private func dockCoordinate(_ index: Int) -> CLLocationCoordinate2D {
        let p = MKMapPoint(me.coordinate)
        let y = p.y + (dockBelow ? 1 : -1) * dockStep * Double(index + 1)
        return MKMapPoint(x: p.x, y: min(max(y, 0), MKMapRect.world.height)).coordinate
    }
    /// Spaces the hanging pills for the rect the camera is about to show.
    private func placeDock(in rect: MKMapRect) {
        let dock = PillDock(at: MKMapPoint(me.coordinate).y, in: rect, count: dockItems.count, height: size.height)
        dockBelow = dock.isBelow
        dockStep = dock.step
    }
    /// Whether My Location is inside `region`, apart from the strip the inspector covers.
    private func shows(_ region: MKCoordinateRegion) -> Bool {
        let open = size.width > 0 ? max(0.2, 1 - Double(trailingInset / size.width)) : 1
        var dLon = me.longitude - (region.center.longitude - region.span.longitudeDelta / 2)
        dLon = dLon.truncatingRemainder(dividingBy: 360)
        if dLon < 0 { dLon += 360 }
        return abs(me.latitude - region.center.latitude) < region.span.latitudeDelta / 2 && dLon < region.span.longitudeDelta * open
    }
    /// For the plot, and for the map while My Location is off screen: the pills stacked on the left edge.
    private var dockedPills: some View {
        let items = dockItems
        return VStack(alignment: .leading, spacing: 6) {
            if !items.isEmpty {
                // On the ground of the pills: the map's own names ran through it.
                Text("Not on the map").font(.caption.weight(.medium)).foregroundStyle(.white).padding(.leading, Theme.Spacing.pt8)
                    .padding(.trailing, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt3)
                    .background(Theme.Map.pill, in: UnevenRoundedRectangle(bottomTrailingRadius: Theme.Radius.pt12, topTrailingRadius: Theme.Radius.pt12))
            }
            ForEach(items) { MapPill(pill: $0, rounded: false, bits: bits, monitor: monitor) }
        }
    }
    private var footer: some View {
        HStack(spacing: 8) {
            if !preview { Text(geo.caption).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(geo.caption) }
            Spacer(minLength: 4)
            attribution.fixedSize().layoutPriority(2)
        }.padding(.leading, Theme.Spacing.pt12).padding(.trailing, Theme.Spacing.pt12 + trailingInset).padding(.vertical, Theme.Spacing.pt5).background(.bar)
    }

    /// Required by the licence of the location data.
    private var attribution: some View {
        HStack(spacing: 8) {
            Link(geo.attribution, destination: geo.attributionURL)
            Link("CC BY 4.0", destination: GeoAttribution.licenseURL)
        }.font(.caption).lineLimit(1)
    }

    // MARK: controls

    private var lookMenu: some View {
        Menu {
            Picker("Map style", selection: Bindable(monitor).mapLook) { ForEach(MapLook.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) } }
                .pickerStyle(.inline)
            Divider()
            locationItems
        } label: {
            Image(systemName: look.symbol).frame(width: 30, height: 28)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.pt8)).overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.pt8).strokeBorder(Color.white.opacity(0.12))
        )
        .help("Map style. Plot draws the places on a plain grid without map tiles, for use offline.").accessibilityLabel("Map style")
        .accessibilityValue(Text(look.title))
    }

    private var zoomButtons: some View {
        VStack(spacing: 8) {
            Button {
                scope()
            } label: {
                Image(systemName: "scope").frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).background(.regularMaterial, in: Circle()).help("Show the selection; press again for the whole world")
            .accessibilityLabel("Fit the map to the places")
            VStack(spacing: 0) {
                Button {
                    zoom(0.5)
                } label: {
                    Image(systemName: "plus").font(.title3).frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Zoom In").accessibilityLabel("Zoom In")
                Divider().frame(width: 22)
                Button {
                    zoom(2)
                } label: {
                    Image(systemName: "minus").font(.title3).frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Zoom Out").accessibilityLabel("Zoom Out")
            }.background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.pt17)).overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.pt17).strokeBorder(Color.white.opacity(0.12)))
        }
    }

    private func zoom(_ factor: Double) {
        var region = visibleRegion
        region.span.latitudeDelta = max(0.05, min(170, region.span.latitudeDelta * factor))
        region.span.longitudeDelta = max(0.05, min(340, region.span.longitudeDelta * factor))
        movedByHand = true
        Motion.run(.standard) { position = .region(region) }
    }

    private func scope() {
        guard MapHands.scopeShowsWorld(hasSelection: mapFocus.hasFocus, movedByHand: movedByHand) else { return fit() }
        // Chosen by hand, so that traffic that comes and goes leaves the camera there.
        movedByHand = true
        placeDock(in: .world)
        Motion.run(.camera) { position = .region(Self.world) }
    }

    // MARK: clicks and drags

    private func clicked(at point: CGPoint) {
        // The second click of a double click zooms the map and takes no second step.
        guard !preview, !MapHands.isLaterClick(NSApp.currentEvent), let project = camera.projection else { return }
        let scene = scene(mapFocus)
        if scene.myMark(project).contains(point) { return startMoving() }
        if MapHands.isEmpty(point, between: scene.marks(project)) { backOut?() }
    }
    private var pointOfMe: CGPoint? {
        if look == .plot { return CGPoint(x: (me.longitude + 180) / 360 * size.width, y: (90 - me.latitude) / 180 * size.height) }
        return projection?(me.coordinate)
    }
    private func startMoving() {
        movedFrom = []
        // The camera stays where it is, so that the pin lands where it is dropped.
        movedByHand = true
        movingMe = true
    }
    private func moveMe(to point: CGPoint) {
        let found =
            look == .plot
            ? CLLocationCoordinate2D(latitude: 90 - point.y / size.height * 180, longitude: point.x / size.width * 360 - 180)
            : visibleRect.flatMap { MapHands.coordinate(at: point, showing: $0, on: size) }
        guard let found, CLLocationCoordinate2DIsValid(found) else { return }
        movedFrom.append(monitor.myLocation)
        setMe(found)
    }
    private func undoMove() {
        guard let before = movedFrom.popLast() else { return }
        monitor.myLocation = before
        monitor.here.refresh()
    }
    private func setMe(_ c: CLLocationCoordinate2D) {
        monitor.myLocation = AppSettings.ManualLocation(
            latitude: c.latitude, longitude: c.longitude, name: String(format: "%.2f, %.2f", c.latitude, c.longitude))
    }

    /// The places the camera frames. With a selection, all of it. Without one, as in the reference, where the traffic is: the
    /// busiest places up to nine tenths of the bytes (at most eight). Far-away stragglers keep their arcs, which leave the map.
    static func framed(_ markers: [GeoMarker], selection: Bool) -> [GeoMarker] {
        let placed = markers.filter(\.isPlaced)
        guard !selection, placed.count > 2 else { return placed }
        let total = placed.reduce(UInt64(0)) { $0 + $1.bytes }
        guard total > 0 else { return Array(placed.sorted { $0.connections > $1.connections }.prefix(5)) }
        var kept: [GeoMarker] = []
        var sum: UInt64 = 0
        for m in placed.sorted(by: { $0.bytes > $1.bytes }) {
            kept.append(m)
            sum += m.bytes
            if Double(sum) >= Double(total) * 0.9 || kept.count == 8 { break }
        }
        return kept
    }
    private func fit(flying: Bool = true) {
        movedByHand = false
        let focus = mapFocus
        let coordinate = { (m: GeoMarker) in m.latitude.flatMap { lat in m.longitude.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } } }
        let rect: MKMapRect
        if !focus.highlightedMarkers.isEmpty {
            // A selected row: fly to its servers only, at city scale for a program and street scale for a domain or host.
            let coordinates = focus.highlightedMarkers.compactMap(coordinate)
            guard let first = coordinates.first else { return }
            let meters: Double = closeUp ? 5_000 : 40_000
            rect = Self.rect(fitting: coordinates, minimum: meters * MKMapPointsPerMeterAtLatitude(first.latitude))
        } else {
            let places = Self.framed(focus.focus, selection: focus.hasFocus).compactMap(coordinate)
            // A selection with nothing on the map (Local Network, Unknown Location) leaves the camera where it is, as in the reference.
            if focus.hasFocus && places.isEmpty { return }
            let coordinates = Self.together(
                focus.hasFocus ? places + [me.coordinate] : [me.coordinate] + places, in: preview ? StillMapFrame.room(on: size) : size,
                trailingInset: trailingInset)
            guard places.count > 0 else {
                placeDock(in: .world)
                move(to: .region(Self.world), flying: flying)
                return
            }
            rect = Self.rect(fitting: coordinates)
        }
        // A map rect, unlike a region, is always shown whole whatever the pane's aspect ratio (a region was clipped at the sides).
        var framed = Self.rect(rect, in: size, trailingInset: trailingInset)
        if !dockItems.isEmpty, focus.highlightedMarkers.isEmpty {
            framed = Self.withRoom(framed, beside: MKMapPoint(me.coordinate), in: size, trailingInset: trailingInset)
        }
        placeDock(in: framed)
        move(to: .rect(framed), flying: flying)
    }
    private func move(to next: MapCameraPosition, flying: Bool) {
        // Setting the place it already flies to would end the flight where the camera is.
        guard next != position else { return }
        if flying { Motion.run(.camera) { position = next } } else { Motion.still { position = next } }
    }

    /// The map rect around every coordinate, with a margin of a fifth on each side and a minimum size, so pins and their pills
    /// never sit on the edge. The default minimum is continent scale, like the reference without a selection.
    static func rect(fitting coordinates: [CLLocationCoordinate2D], minimum: Double = MKMapRect.world.width / 6) -> MKMapRect {
        let points = shortWayRound(coordinates.map(MKMapPoint.init))
        let minX = points.map(\.x).min()!
        let maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!
        let maxY = points.map(\.y).max()!
        let width = max(maxX - minX, minimum)
        let height = max(maxY - minY, minimum * 0.6)
        // A middle past the end of the world is the same place a world earlier.
        let midX = (minX + maxX) / 2
        let x = (midX < MKMapRect.world.width ? midX : midX - MKMapRect.world.width) - width / 2
        let rect = MKMapRect(x: x, y: (minY + maxY) / 2 - height / 2, width: width, height: height)
        return rect.insetBy(dx: -width * 0.2, dy: -height * 0.25)
    }

    /// The world goes round: the points west of its widest empty stretch are counted a world further east, so that a frame round New Zealand and
    /// America crosses the date line.
    private static func shortWayRound(_ points: [MKMapPoint]) -> [MKMapPoint] {
        let xs = points.map(\.x).sorted()
        var widest = (gap: xs.first! + MKMapRect.world.width - xs.last!, west: -Double.infinity)
        for (west, east) in zip(xs, xs.dropFirst()) where east - west > widest.gap { widest = (east - west, west) }
        return points.map { MKMapPoint(x: $0.x > widest.west ? $0.x : $0.x + MKMapRect.world.width, y: $0.y) }
    }
    /// The copy of `point` nearest to the middle of `rect`.
    private static func copy(of point: MKMapPoint, nearest rect: MKMapRect) -> MKMapPoint {
        MKMapPoint(x: rect.midX + (point.x - rect.midX).remainder(dividingBy: MKMapRect.world.width), y: point.y)
    }

    /// The coordinates that fit on the uncovered part of the map together, taking them in order: with more, the camera would show the ocean
    /// between them and none of them.
    static func together(_ coordinates: [CLLocationCoordinate2D], in size: CGSize, trailingInset: CGFloat) -> [CLLocationCoordinate2D] {
        let open = Double(size.width - trailingInset)
        guard open > 0, size.height > 0 else { return coordinates }
        let scale = MKMapRect.world.width / StillMapFrame.narrowestWorld
        var kept: [CLLocationCoordinate2D] = []
        var bounds = MKMapRect.null
        for c in coordinates {
            let point = kept.isEmpty ? MKMapPoint(c) : copy(of: MKMapPoint(c), nearest: bounds)
            let wider = bounds.union(MKMapRect(origin: point, size: MKMapSize(width: 1, height: 1)))
            // A tenth is left free, so that a pin at the edge shows whole.
            guard kept.isEmpty || (wider.width <= open * scale * 0.9 && wider.height <= Double(size.height) * scale * 0.9) else { continue }
            kept.append(c)
            bounds = wider
        }
        return kept
    }

    /// The rect to give the camera so that `rect` shows whole in the part of a `size` view left of `trailingInset`: it is first
    /// widened or heightened to the shape of that part, then extended to the right under the covered strip.
    static func rect(_ rect: MKMapRect, in size: CGSize, trailingInset: CGFloat) -> MKMapRect {
        guard size.width > 0, size.height > 0, trailingInset > 0, trailingInset < size.width * 0.8 else { return rect }
        let open = Double(size.width - trailingInset)
        let aspect = open / Double(size.height)
        var r = rect
        // More than MapKit can show: the margins go, the middle stays.
        let widest = open * MKMapRect.world.width / StillMapFrame.narrowestWorld
        if r.width > widest { r = MKMapRect(x: r.midX - widest / 2, y: r.minY, width: widest, height: r.height) }
        if r.width / r.height < aspect {
            let w = r.height * aspect
            r = MKMapRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height)
            if w > widest { r = r.insetBy(dx: (w - widest) / 2, dy: (r.height - widest / aspect) / 2) }
        } else {
            let h = r.width / aspect
            r = MKMapRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h)
        }
        return MKMapRect(x: r.minX, y: r.minY, width: r.width * Double(size.width) / open, height: r.height)
    }

    /// Half of a pill under this Mac's pin, the zoom buttons at the edge, and a little air.
    private static let pillRoom: Double = 146
    /// The rect, a little wider when `point` is so close to the edge or the inspector that the pills hanging from it would end under that or
    /// under the zoom buttons.
    static func withRoom(_ rect: MKMapRect, beside point: MKMapPoint, in size: CGSize, trailingInset: CGFloat) -> MKMapRect {
        let open = Double(size.width - trailingInset)
        guard open > 2 * pillRoom, rect.width > 0, rect.height > 0 else { return rect }
        // In the shape of the view, as MapKit is going to show it.
        let shape = Double(size.width / size.height)
        let seen = MKMapSize(width: max(rect.width, rect.height * shape), height: max(rect.height, rect.width / shape))
        let rect = rect.insetBy(dx: (rect.width - seen.width) / 2, dy: (rect.height - seen.height) / 2)
        let x = (copy(of: point, nearest: rect).x - rect.minX) / rect.width * Double(size.width)
        let wider = x / (open - pillRoom)
        guard wider > 1, x < Double(size.width) else { return rect }
        // The left edge stays, so everything moves to the left and nothing leaves the picture.
        return MKMapRect(x: rect.minX, y: rect.midY - rect.height * wider / 2, width: rect.width * wider, height: rect.height * wider)
    }

    // MARK: the picture

    /// What the picture is to show: the same as the live map would.
    private var wantedStill: StillMapRequest {
        let rect = StillMapFrame.rect(showing: position.rect ?? MKMapRect.world, on: size)
        return StillMapRequest(rect: rect, size: size, showsRelief: rect.width <= MKMapRect.world.width * 100 / 360)
    }
    /// Takes the clicks on the preview, under Apple's own link.
    private var previewCover: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: clicked).pointerStyle(.link).accessibilityHidden(true)
            if stills.still != nil { AppleMapsMark() }
        }
    }
    private func picture(_ focus: GeoMapFocus) -> some View {
        let scene = scene(focus)
        // The ground takes all the room there is. A picture that gave the card its size kept it from growing with the window.
        return Color.black.overlay {
            if let still = stills.still, let point = StillPins.projection(of: still.request.rect, on: still.request.size) {
                ZStack {
                    Image(decorative: still.image, scale: 1).resizable()
                    StillLines(scene: scene, point: point)
                    StillPins(scene: scene, monitor: monitor, isInteractive: false, size: still.request.size, point: point)
                }
                // While the window changes its size the last picture stays as it is, or grows to cover the card.
                .frame(width: still.request.size.width, height: still.request.size.height)
                .scaleEffect(max(1, size.width / still.request.size.width, size.height / still.request.size.height)).transition(.opacity)
            }
        }
        .overlay { if geo.placed.isEmpty, monitor.feed.hasData { emptyNote } }
        .onAppear(perform: askForPicture)
        .onChange(of: StillMapKeeper.Wish(request: wantedStill, area: position.rect)) { askForPicture() }
        .task {
            for await isOnline in StillMapKeeper.network() {
                stills.networkChanged(isOnline: isOnline, clock: monitor.feed.clock, shown: pictureShown)
            }
        }
        .onDisappear { stills.stop() }
    }
    private func askForPicture() {
        stills.want(.init(request: wantedStill, area: position.rect), clock: monitor.feed.clock, shown: pictureShown)
    }
    private func pictureShown(_ request: StillMapRequest) {
        visibleRect = request.rect
        visibleRegion = MKCoordinateRegion(request.rect)
    }

    // MARK: map

    private func map(_ focus: GeoMapFocus) -> some View {
        mapContent(scene(focus)).overlay(alignment: .bottomLeading) { if !meOnScreen { dockedPills.padding(.bottom, Theme.Spacing.pt34) } }
    }
    private func mapContent(_ scene: MapScene) -> some View {
        MapCanvas(
            scene: scene, isInteractive: !preview, position: position, lastShown: visibleRect, size: size, camera: camera, taken: cameraTaken,
            rested: cameraRested
        )
        .overlay { LivePins(scene: scene, camera: camera, isInteractive: !preview, monitor: monitor).equatable() }
        .onTapGesture(coordinateSpace: .local) { clicked(at: $0) }
        .overlay { if geo.placed.isEmpty, monitor.feed.hasData { emptyNote } }
    }
    private func cameraTaken() {
        movedByHand = true
        // Else the way back to the place it was taken from would be no change.
        position = .automatic
    }
    private func cameraRested(_ rect: MKMapRect, _ region: MKCoordinateRegion) {
        // MapKit also reports a rest after it drew the same place again.
        if visibleRect.map({ !MKMapRectEqualToRect($0, rect) }) ?? true {
            visibleRegion = region
            visibleRect = rect
        }
        meOnScreen = shows(region)
        if !preview {
            // MapKit does not always show the rect it was given: pills spaced for that one ended under its logo and the zoom buttons.
            if !movedByHand, meOnScreen, !dockItems.isEmpty { placeDock(in: rect) }
            monitor.camera = movedByHand ? MapCameraMemory(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height) : nil
        }
    }
    private func scene(_ focus: GeoMapFocus) -> MapScene {
        // Zoomed far out, MapKit turns a relief map into a globe, which hides the pins and bends the arcs. A satellite map with relief is a globe
        // much sooner and hilly close up, and never says where it really draws a place: the pins stood up to 100 points beside theirs.
        let showsRelief = look != .satellite && visibleRegion.span.longitudeDelta <= 100
        var scene = MapScene(
            me: me, arcs: MapScene.arcs(focus), pins: [], pills: dockItems, pillsHangBelow: dockBelow, isSatellite: look == .satellite,
            showsRelief: showsRelief, trailingInset: trailingInset, bits: bits)
        // The names make room for the pills, so they come after them.
        let names = projection.map { nameSides(focus, beside: scene, on: size, $0) } ?? [:]
        scene.pins = pins(names, focus: focus)
        return scene
    }

    private var emptyNote: some View {
        Text(geo.databaseAvailable ? "No located connections in this range." : "No locations to show.")
            .font(.callout).foregroundStyle(.secondary).padding(Theme.Spacing.pt8).background(
                .regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
    }

    private func radius(_ m: GeoMarker) -> CGFloat { MapScene.radius(m, maximum: geo.maximumBytes) }

    /// The pins with a name come last and the most important one on top, so that no other pin is drawn over a name.
    private func pins(_ names: [String: GeoLabelLayout.Side], focus: GeoMapFocus) -> [MapScene.Pin] {
        let hasFocus = focus.hasFocus
        return (focus.placed.filter { names[$0.id] == nil } + focus.placed.reversed().filter { names[$0.id] != nil }).compactMap { m in
            let isChosen = geo.selection.contains(m.id) || highlighted.contains(m.location.place)
            return MapScene.Pin(m, radius: radius(m), isChosen: isChosen, isFaded: hasFocus && !isChosen, name: names[m.id])
        }
    }
    /// Where a place is on the map while the camera rests, or nil before MapKit has shown anything.
    private var projection: ((CLLocationCoordinate2D) -> CGPoint)? { visibleRect.flatMap { StillPins.projection(of: $0, on: size) } }
    /// Which places show their name, and on which side of the pin. `scene` holds the pills they make room for; the plot has none.
    private func nameSides(
        _ focus: GeoMapFocus, beside scene: MapScene?, on area: CGSize, _ project: (CLLocationCoordinate2D) -> CGPoint
    ) -> [String: GeoLabelLayout.Side] {
        func point(_ m: GeoMarker) -> CGPoint { project(CLLocationCoordinate2D(latitude: m.latitude ?? 0, longitude: m.longitude ?? 0)) }
        var taken = [CGRect.square(around: project(me.coordinate), half: 18)]
        if let scene {
            taken += scene.pills.map { pill in
                // Room for as many digits, whatever they are: the names beside it must not move with each connection.
                let digits = String(geo.place(pill.id)?.connections ?? 1_000).count
                return scene.pillMark(pill, count: String(repeating: "0", count: digits), project)
            }
            taken.append(AppleMapsCredit.strip(on: area))
        }
        let pins = focus.nameCandidates.map { m in
            GeoLabelLayout.Pin(id: m.id, centre: point(m), radius: radius(m), label: PinName.size(GeoPlaceText.pillCaption(m), style: .caption1))
        }
        var layout = GeoLabelLayout(bounds: CGRect(x: 0, y: 0, width: area.width - trailingInset, height: area.height).insetBy(dx: 6, dy: 6), taken: taken)
        if preview {
            // Nobody clicks a pin here.
            layout.namesFirstAlways = false
            if let visibleRect, StillMapFrame.printsCities(visibleRect, on: area) { layout.choices = [.printed] }
        }
        let others = focus.placed.prefix(GeoMapFocus.thinArcLimit).map { CGRect.square(around: point($0), half: radius($0)) }
        return layout.sides(for: pins, among: others, limit: focus.nameLimit)
    }

    /// The same places on a plain longitude and latitude grid. It needs no map tiles, so it works offline.
    private func plot(_ focus: GeoMapFocus) -> some View {
        GeometryReader { box in
            let point = { (lat: Double, lon: Double) in CGPoint(x: (lon + 180) / 360 * box.size.width, y: (90 - lat) / 180 * box.size.height) }
            let names = nameSides(focus, beside: nil, on: box.size) { point($0.latitude, $0.longitude) }
            ZStack {
                Canvas { context, size in
                    for lon in stride(from: -180.0, through: 180.0, by: 30.0) {
                        var line = Path()
                        let x = (lon + 180) / 360 * size.width
                        line.move(to: CGPoint(x: x, y: 0))
                        line.addLine(to: CGPoint(x: x, y: size.height))
                        context.stroke(line, with: .color(.secondary.opacity(lon == 0 ? 0.6 : 0.25)), lineWidth: lon == 0 ? 1.2 : 0.6)
                    }
                    for lat in stride(from: -90.0, through: 90.0, by: 30.0) {
                        var line = Path()
                        let y = (90 - lat) / 180 * size.height
                        line.move(to: CGPoint(x: 0, y: y))
                        line.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(line, with: .color(.secondary.opacity(lat == 0 ? 0.6 : 0.25)), lineWidth: lat == 0 ? 1.2 : 0.6)
                    }
                }
                ForEach(pins(names, focus: focus)) { pin in
                    MapPin(pin: pin, geo: geo, isButton: !preview, bits: bits).position(point(pin.latitude, pin.longitude))
                }
                MyPin(me: me).position(point(me.latitude, me.longitude))
            }
        }.background(Color.black.opacity(0.35).onTapGesture { backOut?() }).accessibilityElement(children: .contain).accessibilityLabel(
            "Plot of connections by longitude and latitude")
    }
}

/// What the connections to a place were told, and how its pin and arc show that apart from colour.
enum PinVerdict: CaseIterable {
    case allowed, mixed, blocked
    init(denied: Int, allowed: Int, onlyDenied: Bool) {
        self = onlyDenied ? .blocked : denied > 0 ? .mixed : .allowed
    }
    /// The symbol on the pin's disc. An allowed place has none.
    var symbol: String? {
        switch self {
        case .allowed: nil
        case .mixed: "minus"
        case .blocked: "xmark"
        }
    }
    /// The dashes of a thick arc: none when allowed, even dashes when blocked, dash and dot when mixed.
    var arcDash: [CGFloat] {
        switch self {
        case .allowed: []
        case .mixed: [14, 6, 1, 6]
        case .blocked: [7, 5]
        }
    }
}

/// Reads whether connections go through Private Relay. That is worked out from every connection, which changes with every poll of the
/// service; read by the map itself, it had the whole map built again each time. Here only another answer reaches it.
private struct RelayReader: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Binding var hasRelay: Bool
    var body: some View { Color.clear.onChange(of: monitor.privateRelayCount > 0, initial: true) { _, now in if now != hasRelay { hasRelay = now } } }
}

/// The places of the monitor as a list: the part of the inspector that replaces the list under the old map. Clicking a place selects it.
struct GeoPlacesList: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(SettingsStore.self) private var settingsStore
    var limit = 30
    private var geo: GeoMapModel { monitor.geo }
    private var bits: Bool { settingsStore.settings.controlCenter.rateUnit == .bits }
    @State private var showAll = false

    var body: some View {
        let markers = geo.markers
        VStack(alignment: .leading, spacing: 2) {
            if markers.isEmpty { Text("Nothing in this range.").font(.callout).foregroundStyle(.quiet) }
            ForEach(showAll ? markers : Array(markers.prefix(limit))) { m in
                let selected = geo.selection.contains(m.id)
                Button {
                    geo.toggle(m.id, extend: NSEvent.modifierFlags.contains(.command))
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: icon(m)).foregroundStyle(m.onlyDenied ? AnyShapeStyle(Theme.deny) : AnyShapeStyle(.quiet)).frame(width: 20)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.title).lineLimit(1).truncationMode(.tail)
                            Text(verbatim: GeoPlaceText.rowDetail(m)).font(.caption2).foregroundStyle(
                                m.denied > 0 ? AnyShapeStyle(Theme.deny) : AnyShapeStyle(.quiet)
                            ).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(ByteFormat.string(m.bytes, bits: bits)).font(.caption.monospacedDigit()).foregroundStyle(.quiet).lineLimit(1)
                    }
                    .padding(.horizontal, Theme.Spacing.pt6).padding(.vertical, Theme.Spacing.pt4).contentShape(Rectangle())
                    .background(selected ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
            if !showAll, markers.count > limit {
                Button("\(markers.count - limit) more…") { showAll = true }.buttonStyle(.plain).font(.callout).padding(.leading, Theme.Spacing.pt34).padding(
                    .vertical, Theme.Spacing.pt4)
            }
        }
    }
    private func icon(_ m: GeoMarker) -> String {
        switch m.location.kind {
        case .located: "mappin.circle.fill"
        case .localNetwork: "house.fill"
        case .unknown: "questionmark.circle"
        }
    }
}
