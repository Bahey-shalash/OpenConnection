import SwiftUI
import MapKit
import PolicyService

/// Where this Mac is, the starting point of the arcs. There is no location permission request: the place is worked out from the
/// time zone (and the region setting as a second guess), so it is a city or a capital, not an address.
struct MyLocation: Equatable {
    var latitude: Double, longitude: Double
    var city: String
    var approximate = true
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    var title: String { approximate ? tr("My Location (approximate)") : tr("My Location") }

    /// From the time zone, then the region, then the offset from UTC (the middle of that meridian at 40° north).
    static func current(timeZone: TimeZone = .current, region: String? = Locale.current.region?.identifier) -> MyLocation {
        if let hit = zones[timeZone.identifier] { return MyLocation(latitude: hit.0, longitude: hit.1, city: hit.2) }
        if let region, let hit = regions[region] { return MyLocation(latitude: hit.0, longitude: hit.1, city: hit.2) }
        let hours = Double(timeZone.secondsFromGMT()) / 3600
        return MyLocation(latitude: 40, longitude: max(-180, min(180, hours * 15)), city: "")
    }

    private static let zones: [String: (Double, Double, String)] = [
        "Europe/Zurich": (47.37, 8.54, "Zurich"), "Europe/Berlin": (52.52, 13.40, "Berlin"), "Europe/Paris": (48.86, 2.35, "Paris"),
        "Europe/London": (51.51, -0.13, "London"),
        "Europe/Madrid": (40.42, -3.70, "Madrid"), "Europe/Rome": (41.90, 12.50, "Rome"), "Europe/Amsterdam": (52.37, 4.90, "Amsterdam"),
        "Europe/Brussels": (50.85, 4.35, "Brussels"),
        "Europe/Vienna": (48.21, 16.37, "Vienna"), "Europe/Stockholm": (59.33, 18.07, "Stockholm"), "Europe/Oslo": (59.91, 10.75, "Oslo"),
        "Europe/Copenhagen": (55.68, 12.57, "Copenhagen"),
        "Europe/Helsinki": (60.17, 24.94, "Helsinki"), "Europe/Warsaw": (52.23, 21.01, "Warsaw"), "Europe/Prague": (50.08, 14.44, "Prague"),
        "Europe/Budapest": (47.50, 19.04, "Budapest"),
        "Europe/Athens": (37.98, 23.73, "Athens"), "Europe/Istanbul": (41.01, 28.98, "Istanbul"), "Europe/Moscow": (55.76, 37.62, "Moscow"),
        "Europe/Kyiv": (50.45, 30.52, "Kyiv"),
        "Europe/Kiev": (50.45, 30.52, "Kyiv"), "Europe/Lisbon": (38.72, -9.14, "Lisbon"), "Europe/Dublin": (53.35, -6.26, "Dublin"),
        "Europe/Bucharest": (44.43, 26.10, "Bucharest"),
        "Europe/Luxembourg": (49.61, 6.13, "Luxembourg"), "Atlantic/Reykjavik": (64.15, -21.94, "Reykjavik"),
        "America/New_York": (40.71, -74.01, "New York"), "America/Chicago": (41.88, -87.63, "Chicago"), "America/Denver": (39.74, -104.99, "Denver"),
        "America/Los_Angeles": (34.05, -118.24, "Los Angeles"),
        "America/Phoenix": (33.45, -112.07, "Phoenix"), "America/Anchorage": (61.22, -149.90, "Anchorage"), "Pacific/Honolulu": (21.31, -157.86, "Honolulu"),
        "America/Toronto": (43.65, -79.38, "Toronto"),
        "America/Vancouver": (49.28, -123.12, "Vancouver"), "America/Halifax": (44.65, -63.57, "Halifax"),
        "America/Mexico_City": (19.43, -99.13, "Mexico City"), "America/Sao_Paulo": (-23.55, -46.63, "São Paulo"),
        "America/Argentina/Buenos_Aires": (-34.60, -58.38, "Buenos Aires"), "America/Bogota": (4.71, -74.07, "Bogotá"),
        "America/Santiago": (-33.45, -70.67, "Santiago"), "America/Lima": (-12.05, -77.04, "Lima"),
        "Asia/Tokyo": (35.68, 139.69, "Tokyo"), "Asia/Seoul": (37.57, 126.98, "Seoul"), "Asia/Shanghai": (31.23, 121.47, "Shanghai"),
        "Asia/Hong_Kong": (22.32, 114.17, "Hong Kong"),
        "Asia/Singapore": (1.35, 103.82, "Singapore"), "Asia/Kolkata": (19.08, 72.88, "Mumbai"), "Asia/Calcutta": (19.08, 72.88, "Mumbai"),
        "Asia/Dubai": (25.20, 55.27, "Dubai"),
        "Asia/Riyadh": (24.71, 46.68, "Riyadh"), "Asia/Tehran": (35.69, 51.39, "Tehran"), "Asia/Bangkok": (13.76, 100.50, "Bangkok"),
        "Asia/Jakarta": (-6.21, 106.85, "Jakarta"),
        "Asia/Manila": (14.60, 120.98, "Manila"), "Asia/Karachi": (24.86, 67.01, "Karachi"), "Asia/Dhaka": (23.81, 90.41, "Dhaka"),
        "Asia/Taipei": (25.03, 121.57, "Taipei"),
        "Asia/Jerusalem": (31.77, 35.22, "Jerusalem"), "Asia/Kuala_Lumpur": (3.14, 101.69, "Kuala Lumpur"),
        "Asia/Ho_Chi_Minh": (10.82, 106.63, "Ho Chi Minh City"),
        "Africa/Cairo": (30.04, 31.24, "Cairo"), "Africa/Johannesburg": (-26.20, 28.05, "Johannesburg"), "Africa/Lagos": (6.52, 3.38, "Lagos"),
        "Africa/Nairobi": (-1.29, 36.82, "Nairobi"),
        "Africa/Casablanca": (33.57, -7.59, "Casablanca"), "Africa/Algiers": (36.75, 3.06, "Algiers"), "Africa/Addis_Ababa": (9.03, 38.74, "Addis Ababa"),
        "Australia/Sydney": (-33.87, 151.21, "Sydney"), "Australia/Melbourne": (-37.81, 144.96, "Melbourne"), "Australia/Perth": (-31.95, 115.86, "Perth"),
        "Australia/Brisbane": (-27.47, 153.03, "Brisbane"),
        "Pacific/Auckland": (-36.85, 174.76, "Auckland")
    ]
    private static let regions: [String: (Double, Double, String)] = [
        "CH": (46.95, 7.45, "Bern"), "DE": (52.52, 13.40, "Berlin"), "FR": (48.86, 2.35, "Paris"), "GB": (51.51, -0.13, "London"), "IT": (41.90, 12.50, "Rome"),
        "ES": (40.42, -3.70, "Madrid"),
        "PT": (38.72, -9.14, "Lisbon"), "NL": (52.37, 4.90, "Amsterdam"), "BE": (50.85, 4.35, "Brussels"), "AT": (48.21, 16.37, "Vienna"),
        "IE": (53.35, -6.26, "Dublin"), "SE": (59.33, 18.07, "Stockholm"),
        "NO": (59.91, 10.75, "Oslo"), "DK": (55.68, 12.57, "Copenhagen"), "FI": (60.17, 24.94, "Helsinki"), "PL": (52.23, 21.01, "Warsaw"),
        "CZ": (50.08, 14.44, "Prague"), "GR": (37.98, 23.73, "Athens"),
        "TR": (39.93, 32.86, "Ankara"), "RU": (55.76, 37.62, "Moscow"), "UA": (50.45, 30.52, "Kyiv"), "US": (38.91, -77.04, "Washington"),
        "CA": (45.42, -75.70, "Ottawa"), "MX": (19.43, -99.13, "Mexico City"),
        "BR": (-15.79, -47.88, "Brasília"), "AR": (-34.60, -58.38, "Buenos Aires"), "CL": (-33.45, -70.67, "Santiago"), "CO": (4.71, -74.07, "Bogotá"),
        "AU": (-35.28, 149.13, "Canberra"),
        "NZ": (-41.29, 174.78, "Wellington"), "JP": (35.68, 139.69, "Tokyo"), "KR": (37.57, 126.98, "Seoul"), "CN": (39.90, 116.41, "Beijing"),
        "IN": (28.61, 77.21, "New Delhi"),
        "SG": (1.35, 103.82, "Singapore"), "AE": (24.45, 54.38, "Abu Dhabi"), "SA": (24.71, 46.68, "Riyadh"), "IL": (31.77, 35.22, "Jerusalem"),
        "EG": (30.04, 31.24, "Cairo"),
        "ZA": (-25.75, 28.19, "Pretoria"), "NG": (9.08, 7.40, "Abuja"), "KE": (-1.29, 36.82, "Nairobi"), "HK": (22.32, 114.17, "Hong Kong"),
        "TW": (25.03, 121.57, "Taipei"),
        "TH": (13.76, 100.50, "Bangkok"), "ID": (-6.21, 106.85, "Jakarta"), "PH": (14.60, 120.98, "Manila"), "MY": (3.14, 101.69, "Kuala Lumpur"),
        "VN": (21.03, 105.85, "Hanoi")
    ]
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
struct GeoMapView: View {
    @Bindable var model: AppModel
    /// Places of the row selected in the connection list. Their arcs are drawn and the other pins fade.
    var highlighted: Set<TrafficLocation> = []
    /// The selected row is a domain, host or address rather than a program: the camera goes closer.
    var closeUp = false
    /// Width covered on the right by the floating inspector. The camera frames places in the part left uncovered.
    var trailingInset: CGFloat = 0
    private var geo: GeoMapModel { model.monitor.geo }
    private var bits: Bool { model.store.settings.controlCenter.rateUnit == .bits }

    private enum Look: String, CaseIterable, Identifiable {
        case map, satellite, plot
        var id: String { rawValue }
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
    @State private var look: Look = Look(rawValue: ProcessInfo.processInfo.environment["OPENCONNECTION_MAP_STYLE"] ?? "") ?? .map
    @State private var position: MapCameraPosition = .region(GeoMapView.world)
    @State private var visibleRegion = GeoMapView.world
    /// Where the hanging pills sit: this far apart (map points) below or above My Location. Worked out when the camera is framed
    /// and kept while it is moved by hand, so the pills stay put on the map like everything else on it.
    @State private var dockStep = MKMapRect.world.height / 14
    @State private var dockBelow = true
    /// False when the camera has left My Location: the pills then sit at the map's left edge so they can still be clicked.
    @State private var meOnScreen = true
    /// Set by the zoom buttons and cleared by `fit`, so that the camera, once moved by hand, stays where it was put.
    @State private var zoomedByHand = false
    @State private var size = CGSize(width: 800, height: 600)
    /// The camera is first framed once the real size is known; framing for the placeholder size put places under the inspector.
    @State private var sized = false
    /// Set by hand in the map menu, else the time zone (see `MyLocationProvider`).
    private var me: MyLocation {
        let f = model.monitor.here.fix
        return MyLocation(latitude: f.latitude, longitude: f.longitude, city: f.name, approximate: f.source == .timeZone)
    }
    /// The pin's tooltip: how the place was found.
    private var sourceHelp: String {
        let f = model.monitor.here.fix
        switch f.source {
        case .manual: return tr("Set by hand in the map menu.")
        case .timeZone: return tr("Worked out from the time zone. Set it in the map menu.")
        }
    }
    @State private var searchingPlace = false
    static let world = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 25, longitude: 10), span: MKCoordinateSpan(latitudeDelta: 130, longitudeDelta: 300))
    private static let pinBlue = Color(red: 0.20, green: 0.30, blue: 0.44)

    // MARK: what is drawn

    private var highlightedMarkers: [GeoMarker] { highlighted.isEmpty ? [] : geo.placed.filter { highlighted.contains($0.location) } }
    private var selectedMarkers: [GeoMarker] { geo.placed.filter { geo.selection.contains($0.id) } }
    /// The places that matter right now: the selected row's, else the pins that were clicked, else every place.
    private var focus: [GeoMarker] {
        if !highlightedMarkers.isEmpty { return highlightedMarkers }
        if !selectedMarkers.isEmpty { return selectedMarkers }
        return geo.placed
    }
    private var hasFocus: Bool { !highlightedMarkers.isEmpty || !selectedMarkers.isEmpty }
    /// The places whose arcs are drawn thick and bright: the focus, or with no selection the busiest places with a connection open now.
    private var strongTargets: [GeoMarker] { hasFocus ? Array(focus.prefix(40)) : Array(geo.placed.filter { $0.active > 0 }.prefix(3)) }
    /// Pills are drawn for the focus and, with no selection, for the eight busiest places.
    private var labelled: Set<String> { Set((hasFocus ? focus.prefix(12) : geo.placed.prefix(8)).map(\.id)) }
    /// Changes with the selection: the camera goes to it.
    private var focusKey: String { hasFocus ? focus.map(\.id).sorted().joined(separator: ",") + (closeUp ? "|close" : "") : "" }
    /// Changes as places come and go with the traffic: the camera follows them until it is moved by hand.
    private var placesKey: String { hasFocus ? "" : geo.placed.map(\.id).sorted().joined(separator: ",") }
    private var movedByHand: Bool { zoomedByHand || position.positionedByUser }
    /// Places that cannot be drawn (local network, unknown), docked at the left edge of the map.
    private var docked: [GeoMarker] { geo.unplaced }

    private struct Arc: Identifiable {
        let id: String
        let segments: [[CLLocationCoordinate2D]]
        let strong: Bool
        let denied: Bool
        let mixed: Bool
    }
    private func arc(to m: GeoMarker, strong: Bool) -> Arc? {
        guard let lat = m.latitude, let lon = m.longitude else { return nil }
        let segments = GeoArc.segments(from: me.coordinate, to: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        return segments.isEmpty
            ? nil
            : Arc(id: (strong ? "strong:" : "thin:") + m.id, segments: segments, strong: strong, denied: m.onlyDenied, mixed: m.denied > 0 && m.allowed > 0)
    }
    /// A thin pale arc to every place (up to 150), and on top of them the thick ones.
    private var arcs: [Arc] {
        let strongIDs = Set(strongTargets.map(\.id))
        let thin = geo.placed.prefix(150).filter { !strongIDs.contains($0.id) }.compactMap { arc(to: $0, strong: false) }
        return thin + strongTargets.compactMap { arc(to: $0, strong: true) }
    }
    private static let tropics: [Double] = [66.56, 23.44, 0, -23.44, -66.56]

    // MARK: body

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if look == .plot { plot } else { map }
                lookMenu.padding(10)
            }
            .overlay(alignment: .bottomTrailing) { if look != .plot { zoomButtons.padding(.trailing, 12 + trailingInset).padding(.bottom, 34) } }
            .overlay(alignment: .bottomLeading) { if look == .plot { dockedPills.padding(.bottom, 10) } }
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                size = $0
                if !sized {
                    sized = true
                    fit()
                }
            }
            .environment(\.colorScheme, .dark)
            footer
        }
        .onChange(of: trailingInset) { _, _ in fit() }
        .onChange(of: me) { _, _ in fit() }
        .onChange(of: model.monitor.myLocation) { _, _ in model.monitor.here.refresh() }
        .onAppear { model.monitor.here.refresh() }
        .sheet(isPresented: $searchingPlace) { PlaceSearchSheet { model.monitor.myLocation = $0 } }
    }

    /// The centre of the part of the map the inspector does not cover.
    private var openCentre: CLLocationCoordinate2D {
        var c = visibleRegion.center
        if size.width > 0 { c.longitude -= visibleRegion.span.longitudeDelta * Double(trailingInset / 2 / size.width) }
        return c
    }
    @ViewBuilder private var locationItems: some View {
        Button("Set My Location to the Map Centre") {
            let c = openCentre
            model.monitor.myLocation = AppSettings.ManualLocation(
                latitude: c.latitude, longitude: c.longitude, name: String(format: "%.2f, %.2f", c.latitude, c.longitude))
        }
        Button("Search for My Location…") { searchingPlace = true }
        Button("Use the Time Zone") {
            model.monitor.myLocation = nil
            model.monitor.here.refresh()
        }
        .help("Places this Mac in the city of its time zone. Nothing is looked up on the network.")
    }

    /// Places without coordinates (Local Network, Unknown Location) and Private Relay, as pills that select like a pin.
    private struct DockItem: Identifiable {
        let id: String, title: String, symbol: String?, count: Int, chosen: Bool, denied: Bool, active: Bool, help: String
        let action: () -> Void
    }
    private var dockItems: [DockItem] {
        var items: [DockItem] = []
        let relay = model.monitor.privateRelayCount
        if relay > 0 || model.monitor.onlyPrivateRelay {
            items.append(
                DockItem(
                    id: "relay", title: tr("Private Relay"), symbol: "lock.icloud.fill", count: relay, chosen: model.monitor.onlyPrivateRelay, denied: false,
                    active: false,
                    help: tr("Connections through iCloud Private Relay. Where they really go is hidden from this Mac. Click to list only them.")
                ) { model.monitor.onlyPrivateRelay.toggle() })
        }
        for m in docked {
            items.append(
                DockItem(
                    id: m.id, title: m.title, symbol: nil, count: m.connections, chosen: geo.selection.contains(m.id), denied: m.onlyDenied,
                    active: m.active > 0,
                    help: "\(m.title): \(m.connections) connection(s), \(ByteFormat.string(m.bytes, bits: bits))"
                ) { geo.toggle(m.id, extend: NSEvent.modifierFlags.contains(.command)) })
        }
        return items
    }
    private func dockPill(_ item: DockItem, rounded: Bool) -> some View {
        Button(action: item.action) {
            HStack(spacing: 5) {
                if let symbol = item.symbol { Image(systemName: symbol).font(.caption) }
                Text(verbatim: item.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text("\(item.count)").font(.caption.monospacedDigit()).opacity(0.75)
            }
            .foregroundStyle(.white).padding(.horizontal, rounded ? 12 : 0).padding(.leading, rounded ? 0 : 8).padding(.trailing, rounded ? 0 : 12).padding(
                .vertical, 4
            )
            .background(
                item.chosen ? Color.accentColor : (item.denied ? Theme.deny.opacity(0.8) : Self.pinBlue),
                in: UnevenRoundedRectangle(
                    topLeadingRadius: rounded ? 12 : 0, bottomLeadingRadius: rounded ? 12 : 0, bottomTrailingRadius: 12, topTrailingRadius: 12)
            )
            .overlay(
                UnevenRoundedRectangle(
                    topLeadingRadius: rounded ? 12 : 0, bottomLeadingRadius: rounded ? 12 : 0, bottomTrailingRadius: 12, topTrailingRadius: 12
                ).strokeBorder(Color.white.opacity(rounded ? 0.25 : 0))
            )
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1).fixedSize()
        }.buttonStyle(.plain)
            .help(item.help).accessibilityLabel(Text(verbatim: "\(item.title), \(item.count)")).accessibilityAddTraits(item.chosen ? .isSelected : [])
    }
    /// The place of hanging pill `index` on the map, straight below (or above) My Location.
    private func dockCoordinate(_ index: Int) -> CLLocationCoordinate2D {
        let p = MKMapPoint(me.coordinate)
        let y = p.y + (dockBelow ? 1 : -1) * dockStep * Double(index + 1)
        return MKMapPoint(x: p.x, y: min(max(y, 0), MKMapRect.world.height)).coordinate
    }
    /// Spaces the hanging pills for the rect the camera is about to show: below My Location when there is room, else above.
    private func placeDock(in rect: MKMapRect) {
        let p = MKMapPoint(me.coordinate)
        let count = Double(max(dockItems.count, 1))
        let roomBelow = rect.maxY - p.y
        let roomAbove = p.y - rect.minY
        dockBelow = roomBelow >= rect.height * 0.25 || roomBelow >= roomAbove
        let room = max(dockBelow ? roomBelow : roomAbove, rect.height * 0.2)
        dockStep = min(rect.height * 0.12, max(rect.height * 0.06, room * 0.85 / (count + 0.5)))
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
        VStack(alignment: .leading, spacing: 6) { ForEach(dockItems) { dockPill($0, rounded: false) } }
    }
    private var footer: some View {
        HStack(spacing: 8) {
            Text(geo.status).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(geo.status)
            Spacer(minLength: 4)
            if geo.hasSelection { Button("Show All Places") { geo.clearSelection() }.buttonStyle(.link).font(.caption).fixedSize() }
            // Required by the licence of the location data.
            Link(geo.attribution, destination: geo.attributionURL).font(.caption).lineLimit(1).fixedSize().layoutPriority(2)
            Link("CC BY 4.0", destination: GeoAttribution.licenseURL).font(.caption).lineLimit(1).fixedSize().layoutPriority(2)
        }.padding(.leading, 12).padding(.trailing, 12 + trailingInset).padding(.vertical, 5).background(.bar)
    }

    // MARK: controls

    private var lookMenu: some View {
        Menu {
            Picker("Map style", selection: $look) { ForEach(Look.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) } }.pickerStyle(.inline)
            Divider()
            locationItems
        } label: {
            Image(systemName: look.symbol).frame(width: 30, height: 28)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.12)))
        .help("Map style. Plot draws the places on a plain grid without map tiles, for use offline.").accessibilityLabel("Map style")
    }

    private var zoomButtons: some View {
        VStack(spacing: 8) {
            Button {
                fit()
            } label: {
                Image(systemName: "scope").frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).background(.regularMaterial, in: Circle()).help("Show the places in the selection").accessibilityLabel(
                "Fit the map to the places")
            VStack(spacing: 0) {
                Button {
                    zoom(0.5)
                } label: {
                    Image(systemName: "plus").font(.title3).frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Zoom in").accessibilityLabel("Zoom in")
                Divider().frame(width: 22)
                Button {
                    zoom(2)
                } label: {
                    Image(systemName: "minus").font(.title3).frame(width: 34, height: 34).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Zoom out").accessibilityLabel("Zoom out")
            }.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17)).overlay(
                RoundedRectangle(cornerRadius: 17).strokeBorder(Color.white.opacity(0.12)))
        }
    }

    private func zoom(_ factor: Double) {
        var region = visibleRegion
        region.span.latitudeDelta = max(0.05, min(170, region.span.latitudeDelta * factor))
        region.span.longitudeDelta = max(0.05, min(340, region.span.longitudeDelta * factor))
        zoomedByHand = true
        withAnimation(.easeInOut(duration: 0.25)) { position = .region(region) }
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
    private func fit() {
        zoomedByHand = false
        let coordinate = { (m: GeoMarker) in m.latitude.flatMap { lat in m.longitude.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } } }
        let rect: MKMapRect
        if !highlightedMarkers.isEmpty {
            // A selected row: fly to its servers only, at city scale for a program and street scale for a domain or host.
            let coordinates = highlightedMarkers.compactMap(coordinate)
            guard let first = coordinates.first else { return }
            let meters: Double = closeUp ? 5_000 : 40_000
            rect = Self.rect(fitting: coordinates, minimum: meters * MKMapPointsPerMeterAtLatitude(first.latitude))
        } else {
            let places = Self.framed(focus, selection: hasFocus).compactMap(coordinate)
            // A selection with nothing on the map (Local Network, Unknown Location) leaves the camera where it is, as in the reference.
            if hasFocus && places.isEmpty { return }
            let coordinates = places + [me.coordinate]
            guard coordinates.count > 1 else {
                placeDock(in: .world)
                withAnimation(.easeInOut(duration: 0.35)) { position = .region(Self.world) }
                return
            }
            rect = Self.rect(fitting: coordinates)
        }
        // A map rect, unlike a region, is always shown whole whatever the pane's aspect ratio (a region was clipped at the sides).
        let framed = Self.rect(rect, in: size, trailingInset: trailingInset)
        placeDock(in: framed)
        withAnimation(.easeInOut(duration: 0.8)) { position = .rect(framed) }
    }

    /// The map rect around every coordinate, with a margin of a fifth on each side and a minimum size, so pins and their pills
    /// never sit on the edge. The default minimum is continent scale, like the reference without a selection.
    static func rect(fitting coordinates: [CLLocationCoordinate2D], minimum: Double = MKMapRect.world.width / 6) -> MKMapRect {
        let points = coordinates.map(MKMapPoint.init)
        let minX = points.map(\.x).min()!
        let maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!
        let maxY = points.map(\.y).max()!
        let width = max(maxX - minX, minimum)
        let height = max(maxY - minY, minimum * 0.6)
        let rect = MKMapRect(x: (minX + maxX) / 2 - width / 2, y: (minY + maxY) / 2 - height / 2, width: width, height: height)
        return rect.insetBy(dx: -width * 0.2, dy: -height * 0.25)
    }

    /// The rect to give the camera so that `rect` shows whole in the part of a `size` view left of `trailingInset`: it is first
    /// widened or heightened to the shape of that part, then extended to the right under the covered strip.
    static func rect(_ rect: MKMapRect, in size: CGSize, trailingInset: CGFloat) -> MKMapRect {
        guard size.width > 0, size.height > 0, trailingInset > 0, trailingInset < size.width * 0.8 else { return rect }
        let open = Double(size.width - trailingInset)
        let aspect = open / Double(size.height)
        var r = rect
        if r.width / r.height < aspect {
            let w = r.height * aspect
            r = MKMapRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height)
        } else {
            let h = r.width / aspect
            r = MKMapRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h)
        }
        return MKMapRect(x: r.minX, y: r.minY, width: r.width * Double(size.width) / open, height: r.height)
    }

    /// The area that holds every coordinate with some margin.
    static func region(fitting coordinates: [CLLocationCoordinate2D]) -> MKCoordinateRegion {
        let lats = coordinates.map(\.latitude)
        let lons = coordinates.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(), let minLon = lons.min(), let maxLon = lons.max() else { return world }
        let latSpan = min(170, max(20, (maxLat - minLat) * 1.5))
        let lonSpan = min(340, max(30, (maxLon - minLon) * 1.5))
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: latSpan, longitudeDelta: lonSpan))
    }

    // MARK: map

    private var map: some View {
        mapContent.overlay(alignment: .bottomLeading) { if !meOnScreen { dockedPills.padding(.bottom, 34) } }
    }
    private var mapContent: some View {
        Map(position: $position, interactionModes: [.pan, .zoom]) {
            // Arctic circle, tropics, equator and Antarctic circle as thin dashed lines.
            ForEach(Self.tropics, id: \.self) { lat in
                MapPolyline(coordinates: stride(from: -180.0, through: 180.0, by: 60.0).map { CLLocationCoordinate2D(latitude: lat, longitude: $0) })
                    .stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
            ForEach(arcs) { arc in
                ForEach(Array(arc.segments.enumerated()), id: \.offset) { _, points in
                    if arc.strong {
                        MapPolyline(coordinates: points).stroke(Color.black.opacity(0.35), lineWidth: 6)
                        // Dashed as well as red, so a denial is not told by colour alone.
                        if arc.denied {
                            MapPolyline(coordinates: points).stroke(Theme.deny, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [7, 5]))
                        } else if arc.mixed {
                            MapPolyline(coordinates: points).stroke(
                                Gradient(colors: [Theme.allow, .yellow, Theme.deny]), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        } else {
                            MapPolyline(coordinates: points).stroke(Theme.allow, lineWidth: 3)
                        }
                    } else {
                        MapPolyline(coordinates: points).stroke(Color(red: 0.78, green: 0.88, blue: 1).opacity(0.5), lineWidth: 1.4)
                    }
                }
            }
            // The hanging pills, on the map itself so that they move with it exactly. A selected pill keeps its line alone.
            let items = dockItems
            let anyChosen = items.contains(where: \.chosen)
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                if !anyChosen || item.chosen {
                    MapPolyline(coordinates: [me.coordinate, dockCoordinate(i)])
                        .stroke(
                            item.chosen ? Color.accentColor.opacity(0.9) : Color(red: 0.78, green: 0.88, blue: 1).opacity(0.55),
                            lineWidth: item.chosen ? 2 : 1.6)
                }
                Annotation(item.title, coordinate: dockCoordinate(i), anchor: dockBelow ? .top : .bottom) { dockPill(item, rounded: true) }.annotationTitles(
                    .hidden)
            }
            ForEach(geo.placed) { m in
                if let lat = m.latitude, let lon = m.longitude {
                    Annotation(m.title, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), anchor: .center) { pin(m) }.annotationTitles(.hidden)
                }
            }
            // Last, so it stays on top of server pins nearby (with a server next door it was hidden under the pin).
            Annotation(me.title, coordinate: me.coordinate, anchor: .center) { myPin }.annotationTitles(.hidden)
        }
        .mapStyle(
            look == .satellite
                ? .hybrid(elevation: elevation, pointsOfInterest: .excludingAll) : .standard(elevation: elevation, emphasis: .automatic, pointsOfInterest: .all)
        )
        .mapControls {}
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleRegion = context.region
            meOnScreen = shows(context.region)
        }
        .onAppear {
            fit()
            MapScrollZoom.install()
        }
        .onChange(of: focusKey) { _, _ in fit() }
        .onChange(of: placesKey) { _, _ in if !movedByHand { fit() } }
        .overlay { if geo.placed.isEmpty { emptyNote } }
        .accessibilityLabel("World map of connections")
    }

    /// The terrain relief is drawn when zoomed in. Zoomed far out, MapKit turns a relief map into a globe, which hides the pins and bends the arcs.
    private var elevation: MapStyle.Elevation { visibleRegion.span.longitudeDelta > 100 ? .flat : .realistic }

    private var emptyNote: some View {
        Text(geo.databaseAvailable ? "No located connections in this range." : "No locations to show.")
            .font(.callout).foregroundStyle(.secondary).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
    }

    /// My Location: a round dark-blue pin with a laptop and a light ring, without a caption, as in the reference. Where it
    /// was found (set by hand, or the time zone) is in the tooltip; setting it by hand is in the map menu.
    private var myPin: some View {
        Image(systemName: "laptopcomputer").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 36, height: 36).background(Color(red: 0.16, green: 0.25, blue: 0.40), in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.75), lineWidth: 2.5)).shadow(color: .black.opacity(0.4), radius: 3)
            .help(me.title + (me.city.isEmpty ? "" : ": " + me.city) + "\n" + sourceHelp)
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: me.title))
    }

    private func pill(_ text: String, tint: Color = Self.pinBlue) -> some View {
        Text(verbatim: text).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1).fixedSize().padding(.horizontal, 9).padding(.vertical, 3)
            .background(tint, in: Capsule()).overlay(Capsule().strokeBorder(Color.white.opacity(0.25))).shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }

    /// A light disc with a blue ring, a little larger with more traffic. The ring turns orange or red when connections were denied.
    private func pin(_ m: GeoMarker) -> some View {
        let r = GeoMapModel.radius(bytes: m.bytes, maximum: geo.maximumBytes, smallest: 7, largest: 14)
        let chosen = geo.selection.contains(m.id) || highlighted.contains(m.location)
        let faded = hasFocus && !chosen
        let ring: Color = m.onlyDenied ? Theme.deny : m.denied > 0 ? Theme.ask : Color(red: 0.42, green: 0.53, blue: 0.66)
        let caption = m.location.city ?? m.title
        return Button {
            geo.toggle(m.id, extend: NSEvent.modifierFlags.contains(.command))
        } label: {
            ZStack {
                Circle().fill(ring.opacity(0.35)).frame(width: r * 2 + 6, height: r * 2 + 6)
                Circle().fill(Color(white: 0.86)).frame(width: r * 2, height: r * 2)
                Circle().strokeBorder(chosen ? Color.white : ring, lineWidth: chosen ? 3.5 : 3).frame(width: r * 2 + 1, height: r * 2 + 1)
            }
            .shadow(color: .black.opacity(0.35), radius: 3)
            .overlay(alignment: .top) { if chosen || labelled.contains(m.id) { pill(caption).offset(y: -r - 18) } }
            .opacity(faded ? 0.5 : 1)
        }.buttonStyle(.plain)
            .help("\(m.title): \(m.connections) connection(s), \(ByteFormat.string(m.bytes, bits: bits))")
            .accessibilityLabel(Text("\(m.title), \(m.connections) connection(s), \(ByteFormat.string(m.bytes, bits: bits))"))
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// The same places on a plain longitude and latitude grid. It needs no map tiles, so it works offline.
    private var plot: some View {
        GeometryReader { box in
            let point = { (lat: Double, lon: Double) in CGPoint(x: (lon + 180) / 360 * box.size.width, y: (90 - lat) / 180 * box.size.height) }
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
                ForEach(geo.placed) { m in
                    if let lat = m.latitude, let lon = m.longitude { pin(m).position(point(lat, lon)) }
                }
                myPin.position(point(me.latitude, me.longitude))
            }
        }.background(Color.black.opacity(0.35)).accessibilityLabel("Plot of connections by longitude and latitude")
    }
}

/// The places of the monitor as a list: the part of the inspector that replaces the list under the old map. Clicking a place selects it.
struct GeoPlacesList: View {
    @Bindable var model: AppModel
    var limit = 30
    private var geo: GeoMapModel { model.monitor.geo }
    private var bits: Bool { model.store.settings.controlCenter.rateUnit == .bits }
    @State private var showAll = false

    var body: some View {
        let markers = geo.markers
        VStack(alignment: .leading, spacing: 2) {
            if markers.isEmpty { Text("Nothing in this range.").font(.callout).foregroundStyle(.secondary) }
            ForEach(showAll ? markers : Array(markers.prefix(limit))) { m in
                let selected = geo.selection.contains(m.id)
                Button {
                    geo.toggle(m.id, extend: NSEvent.modifierFlags.contains(.command))
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: icon(m)).foregroundStyle(m.onlyDenied ? Theme.deny : .secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.title).lineLimit(1).truncationMode(.tail)
                            Text("\(m.connections) connection(s)" + (m.denied > 0 ? ", \(m.denied) denied" : "")).font(.caption2).foregroundStyle(
                                m.denied > 0 ? Theme.deny : .secondary
                            ).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(ByteFormat.string(m.bytes, bits: bits)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
                    .background(selected ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
            if !showAll, markers.count > limit {
                Button("\(markers.count - limit) more…") { showAll = true }.buttonStyle(.plain).font(.callout).padding(.leading, 34).padding(.vertical, 4)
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

/// Finds a place by name with Apple Maps search (the same service as the map tiles) and returns it as My Location.
private struct PlaceSearchSheet: View {
    let choose: (AppSettings.ManualLocation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Search for My Location").font(.headline)
            TextField("City or address", text: $query).textFieldStyle(.roundedBorder).onSubmit { Task { await search() } }
            if let problem { Text(verbatim: problem).font(.callout).foregroundStyle(.secondary) }
            List(results, id: \.self) { item in
                Button {
                    pick(item)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.name ?? "").font(.body)
                        if let detail = item.placemark.title, detail != item.name {
                            Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }.buttonStyle(.plain)
            }.frame(minHeight: 180)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Search") { Task { await search() } }.keyboardShortcut(.defaultAction).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16).frame(width: 420, height: 340)
    }
    private func search() async {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.address, .pointOfInterest]
        do {
            results = Array(try await MKLocalSearch(request: request).start().mapItems.prefix(12))
            problem = results.isEmpty ? tr("No places found.") : nil
        } catch {
            results = []
            problem = tr("The search did not work. Check the connection, or set My Location to the map centre instead.")
        }
    }
    private func pick(_ item: MKMapItem) {
        let c = item.placemark.coordinate
        choose(
            AppSettings.ManualLocation(
                latitude: c.latitude, longitude: c.longitude,
                name: item.placemark.locality ?? item.name ?? String(format: "%.2f, %.2f", c.latitude, c.longitude)))
        dismiss()
    }
}

/// Scrolling zooms the map around the pointer, as in most map apps, when the scroll comes from a mouse wheel (no gesture phase)
/// or with Option or Command held. Two-finger scrolling on a trackpad still pans and a pinch still zooms (MapKit's own). In a
/// virtual machine pinches never reach the guest's apps and scrolling arrives as wheel events, so this is how one zooms there.
@MainActor enum MapScrollZoom {
    private static var monitor: Any?
    /// The map width is multiplied by 2^(-delta × factor): precise (pixel) deltas are much smaller than wheel lines.
    private static let preciseFactor = 0.006, lineFactor = 0.12
    private static let narrowest = MKMapRect.world.width / 200_000

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in zoom(event) ? nil : event }
    }

    /// Zooms the map under the pointer and says whether it did (the event is then not passed on).
    private static func zoom(_ event: NSEvent) -> Bool {
        let wheel = event.phase.isEmpty && event.momentumPhase.isEmpty
        guard wheel || !event.modifierFlags.isDisjoint(with: [.option, .command]), event.scrollingDeltaY != 0,
            let mapView = map(under: event)
        else { return false }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? preciseFactor : lineFactor)
        let scale = pow(2, -Double(delta))
        let visible = mapView.visibleMapRect
        let width = min(max(visible.width * scale, narrowest), MKMapRect.world.width)
        let f = width / visible.width
        guard f != 1 else { return true }
        // The point under the pointer stays where it is.
        let anchor = MKMapPoint(mapView.convert(mapView.convert(event.locationInWindow, from: nil), toCoordinateFrom: mapView))
        let rect = MKMapRect(x: anchor.x - (anchor.x - visible.minX) * f, y: anchor.y - (anchor.y - visible.minY) * f, width: width, height: visible.height * f)
        mapView.setVisibleMapRect(rect, animated: false)
        return true
    }

    private static func map(under event: NSEvent) -> MKMapView? {
        var view = event.window?.contentView?.hitTest(event.locationInWindow)
        while let v = view {
            if let map = v as? MKMapView { return map }
            view = v.superview
        }
        return nil
    }
}
