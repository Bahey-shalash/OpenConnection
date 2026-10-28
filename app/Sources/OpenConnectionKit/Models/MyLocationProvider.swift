import Foundation
import CoreLocation
import Observation
import GeoLookup

/// Where this Mac is, for the start of the map's arcs, found the way the reference does it: Location Services (Wi-Fi
/// positioning) when allowed, else this network's public address looked up in the built-in location database, else the
/// time zone. A place set by hand wins over all of them. Nothing found here leaves the Mac.
@MainActor @Observable public final class MyLocationProvider: NSObject {
    public enum Source: String, Sendable { case manual, locationServices, network, timeZone }
    public struct Fix: Equatable, Sendable {
        public var latitude: Double, longitude: Double
        public var name: String
        public var source: Source
    }
    public private(set) var fix: Fix
    public private(set) var busy = false
    /// The public address of this network when the network lookup ran (shown in the menu, never stored).
    public private(set) var publicAddress: String?
    public var manual: () -> AppSettings.ManualLocation? = { nil }
    /// Replaced in tests. Production asks Cloudflare's resolver address for this network's public address (`/cdn-cgi/trace`).
    public var fetchPublicAddress: @Sendable () async -> String? = MyLocationProvider.cloudflareTrace
    /// Replaced in tests. Production reads the database bundled with the app.
    public var locate: @Sendable (String) async -> GeoLocation? = MyLocationProvider.bundledLookup
    private var manager: CLLocationManager?
    private var waiting: CheckedContinuation<CLLocation?, Never>?

    public override init() {
        let zone = MyLocation.current()
        fix = Fix(latitude: zone.latitude, longitude: zone.longitude, name: zone.city, source: .timeZone)
        super.init()
    }

    /// Works the place out again. `askPermission` shows the Location Services prompt when it was never answered.
    public func refresh(askPermission: Bool = true) async {
        if let m = manual(), m.isValid { fix = Fix(latitude: m.latitude, longitude: m.longitude, name: m.name, source: .manual); return }
        guard !busy else { return }
        busy = true; defer { busy = false }
        if let here = await locationServices(askPermission: askPermission) {
            let name = await Self.placeName(here) ?? String(format: "%.2f, %.2f", here.coordinate.latitude, here.coordinate.longitude)
            fix = Fix(latitude: here.coordinate.latitude, longitude: here.coordinate.longitude, name: name, source: .locationServices); return
        }
        if let address = await fetchPublicAddress(), let place = await locate(address), let lat = place.latitude, let lon = place.longitude {
            publicAddress = address
            fix = Fix(latitude: lat, longitude: lon, name: place.city ?? place.region ?? place.countryCode, source: .network); return
        }
        let zone = MyLocation.current()
        fix = Fix(latitude: zone.latitude, longitude: zone.longitude, name: zone.city, source: .timeZone)
    }

    // MARK: Location Services

    private func locationServices(askPermission: Bool) async -> CLLocation? {
        guard CLLocationManager.locationServicesEnabled() else { return nil }
        let manager = self.manager ?? CLLocationManager()
        self.manager = manager; manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyKilometer
        switch manager.authorizationStatus {
        case .denied, .restricted: return nil
        case .notDetermined:
            guard askPermission else { return nil }
            manager.requestWhenInUseAuthorization()
        default: break
        }
        if let recent = manager.location, recent.timestamp.timeIntervalSinceNow > -3600 { return recent }
        return await withCheckedContinuation { continuation in
            waiting = continuation
            if manager.authorizationStatus != .notDetermined { manager.requestLocation() }
            Task { try? await Task.sleep(for: .seconds(15)); self.finish(nil) }
        }
    }
    private func finish(_ location: CLLocation?) { waiting?.resume(returning: location); waiting = nil }

    private static func placeName(_ location: CLLocation) async -> String? {
        let marks = try? await CLGeocoder().reverseGeocodeLocation(location)
        return marks?.first.flatMap { $0.locality ?? $0.administrativeArea ?? $0.country }
    }

    // MARK: network address

    /// `ip=` from https://1.1.1.1/cdn-cgi/trace: one small HTTPS request to the resolver address, no cookies or cache.
    public nonisolated static let cloudflareTrace: @Sendable () async -> String? = {
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 6; config.httpCookieStorage = nil; config.urlCache = nil
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        guard let url = URL(string: "https://1.1.1.1/cdn-cgi/trace"), let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8) else { return nil }
        return publicAddress(fromTrace: text)
    }
    nonisolated static func publicAddress(fromTrace text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("ip=") {
            let value = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            return IPAddressText.isIP(value) ? value : nil
        }
        return nil
    }

    private nonisolated static let database = LockedDatabase()
    public nonisolated static let bundledLookup: @Sendable (String) async -> GeoLocation? = { address in
        await Task.detached(priority: .utility) { database.lookup(address) }.value
    }
    /// The database in the app bundle (`Contents/Library/LaunchServices/geoip.ocgeo`, the daemon's seed), opened on first use.
    private final class LockedDatabase: @unchecked Sendable {
        private let lock = NSLock()
        private var opened: GeoDatabase??
        func lookup(_ address: String) -> GeoLocation? {
            lock.lock(); defer { lock.unlock() }
            if opened == nil {
                let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/geoip.ocgeo")
                opened = .some((try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap { try? GeoDatabase(data: $0, verifyChecksum: false) })
            }
            return opened??.lookup(address)
        }
    }
}

extension MyLocationProvider: CLLocationManagerDelegate {
    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let last = locations.last
        Task { @MainActor in self.finish(last) }
    }
    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }
    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            switch status {
            case .denied, .restricted: self.finish(nil)
            case .notDetermined: break
            default: if self.waiting != nil { self.manager?.requestLocation() }
            }
        }
    }
}
