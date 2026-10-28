import Foundation
import Network
import Observation
import GeoLookup

/// Where this Mac is, for the start of the map's arcs, found as the reference does it: where the internet sees this Mac,
/// that is this network's public address looked up in the built-in location database (a VPN moves it, as it moves you for
/// every server). Without an answer the time zone is used. A place set by hand wins. Location Services is never asked.
@MainActor @Observable public final class MyLocationProvider {
    public enum Source: String, Sendable { case manual, network, timeZone }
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
    private var pathMonitor: NWPathMonitor?
    private var pathChange: Task<Void, Never>?
    private var sawFirstPath = false

    public init() {
        let zone = MyLocation.current()
        fix = Fix(latitude: zone.latitude, longitude: zone.longitude, name: zone.city, source: .timeZone)
    }

    /// Works the place out again.
    public func refresh() async {
        if let m = manual(), m.isValid { fix = Fix(latitude: m.latitude, longitude: m.longitude, name: m.name, source: .manual); return }
        guard !busy else { return }
        busy = true; defer { busy = false }
        if let address = await fetchPublicAddress(), let place = await locate(address), let lat = place.latitude, let lon = place.longitude {
            publicAddress = address
            fix = Fix(latitude: lat, longitude: lon, name: place.city ?? place.region ?? place.countryCode, source: .network); return
        }
        // A lookup that fails (offline for a moment, a network change in progress) keeps the last network answer: the time
        // zone only stands in until the network has answered once.
        guard fix.source != .network else { return }
        publicAddress = nil
        let zone = MyLocation.current()
        fix = Fix(latitude: zone.latitude, longitude: zone.longitude, name: zone.city, source: .timeZone)
    }

    /// Looks again whenever the network changes (another Wi-Fi network, a VPN going up or down), a few seconds after it
    /// settles. Idempotent.
    public func followNetworkChanges() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self else { return }
                // The first update only reports the network the app started on, which `refresh` already covers.
                guard self.sawFirstPath else { self.sawFirstPath = true; return }
                // A newer change replaces one still waiting, never a lookup that has started (cancelling it lost the answer).
                self.pathChange?.cancel()
                self.pathChange = Task {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    Task { await self.refresh() }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "local.openconnection.mylocation", qos: .utility))
        pathMonitor = monitor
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
