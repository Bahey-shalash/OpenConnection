import Clocks
import FileSystemPort
import Foundation
import GeoLookup
import HTTPTransport
import PolicyService
import PolicyWire

/// The service's view of the geolocation database: answers lookups from the currently loaded file and swaps to a new file after an
/// update. Original design; the database is DB-IP "IP to City Lite" (CC BY 4.0) in the compact format of the `GeoLookup` package.
public final class GeoDatabaseProvider: GeoLocationProviding, @unchecked Sendable {
    private let store: GeoDatabaseStore
    private let lock = NSLock()
    private var database: GeoDatabase?
    public init(store: GeoDatabaseStore) {
        self.store = store
        database = store.openCurrent()
    }

    public var hasDatabase: Bool { lock.withLock { database != nil } }
    public var metadata: GeoMetadata? { lock.withLock { database?.metadata } }
    /// Opens the current file again (after an update). The old database stays in use if the new one cannot be opened.
    @discardableResult
    public func reload() -> Bool {
        guard let fresh = store.openCurrent() else { return false }
        lock.withLock { database = fresh }
        return true
    }

    public func location(forAddress address: String) -> TrafficLocation? {
        guard let found = lock.withLock({ database })?.lookup(address) else { return nil }
        return TrafficLocation(
            kind: .located, countryCode: found.countryCode, continentCode: found.continentCode, region: found.region, city: found.city,
            latitude: found.latitude, longitude: found.longitude)
    }
    public var attribution: String? { lock.withLock { database?.metadata.attribution } }
    public var attributionURL: String? { lock.withLock { database?.metadata.attributionURL } }
}

/// HTTPS download of one file from the DB-IP host over the host's `HTTPTransport`. Refuses every redirect (the file is served
/// directly), any address but the DB-IP host, anything but 200, and anything larger than the limit, which the transport notices from the
/// headers and again while the bytes arrive. A refused or failed download leaves no file behind.
public struct HTTPGeoDownloader: GeoDownloading {
    public static let userAgent = "OpenConnection-GeoUpdater/1"
    private let transport: any HTTPTransport
    private let fileSystem: any FileSystem
    public var requestTimeout: TimeInterval = 60
    public var totalTimeout: TimeInterval = 1_800

    public init(transport: any HTTPTransport, fileSystem: any FileSystem) {
        self.transport = transport
        self.fileSystem = fileSystem
    }

    public func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws {
        guard GeoSource.isAllowedDownload(url) else { throw GeoError.downloadRefused("only https://\(GeoSource.allowedDownloadHost) is allowed") }
        let limits = TransportLimits(maximumRedirects: 0, maximumBodyBytes: maximumBytes) { GeoSource.isAllowedDownload($0) }
        let request = HTTPRequest(url: url, headers: ["User-Agent": Self.userAgent], timeout: requestTimeout, totalTimeout: totalTimeout)
        let failure: GeoError?
        do {
            let response = try await transport.download(request, to: destination, limits: limits)
            switch try? ResponsePolicy().evaluate(status: response.status, headers: response.headers, conditional: false) {
            case .content: failure = nil
            default: failure = response.status == 404 ? .notFound : .downloadFailed("HTTP status \(response.status)")
            }
        } catch {
            failure = Self.mapped(error)
        }
        if let failure {
            try? fileSystem.remove(destination)
            throw failure
        }
    }

    private static func mapped(_ error: HTTPTransportError) -> GeoError {
        switch error {
        case .refusedURL, .refusedRedirect, .tooManyRedirects: return .downloadRefused("redirect refused")
        case .bodyTooLarge(let limit): return .downloadRefused("larger than \(limit) bytes")
        case .timedOut: return .downloadFailed("network error: timed out")
        case .cancelled: return .downloadFailed("network error: cancelled")
        case .transport: return .downloadFailed("network error")
        }
    }
}

/// Runs `GeoDatabaseUpdater` in the background: the first check shortly after start, then every `checkInterval`. The updater itself decides
/// whether anything is due (monthly), so most checks do nothing and touch no network. Both gaps are wall time on the injected clock
/// (`sleep(until:)`), so a check that fell due while the Mac slept runs on wake. Original design.
public actor GeoUpdateScheduler {
    private let updater: GeoDatabaseUpdater
    private let provider: GeoDatabaseProvider
    private let clock: any WallClock
    private let startDelay: TimeInterval
    private let checkInterval: TimeInterval
    private var loop: Task<Void, Never>?
    private var sleeper: Task<Void, Never>?
    private var onInstalled: (@Sendable () async -> Void)?
    public private(set) var lastOutcome: GeoUpdateOutcome?
    public private(set) var checks = 0

    public init(
        updater: GeoDatabaseUpdater, provider: GeoDatabaseProvider, clock: any WallClock, startDelay: TimeInterval = 120,
        checkInterval: TimeInterval = 6 * 3600
    ) {
        self.updater = updater
        self.provider = provider
        self.clock = clock
        self.startDelay = max(0, startDelay)
        self.checkInterval = max(60, checkInterval)
    }
    /// Called after a new database was installed and loaded.
    public func setInstalledHandler(_ handler: (@Sendable () async -> Void)?) { onInstalled = handler }
    public var isRunning: Bool { loop != nil }
    public func start() {
        guard loop == nil else { return }
        loop = Task { await self.run() }
    }
    public func stop() async {
        let running = loop
        loop = nil
        running?.cancel()
        sleeper?.cancel()
        await running?.value
    }
    private func sleep(_ seconds: TimeInterval) async {
        let clock = clock
        let deadline = clock.now().addingTimeInterval(seconds)
        let task = Task<Void, Never> { _ = try? await clock.sleep(until: deadline) }
        sleeper = task
        // The sleeper is not a child task: when stop() ran before it existed, cancel it here or stop() waits out the whole delay.
        if Task.isCancelled { task.cancel() }
        await task.value
        sleeper = nil
    }
    private func run() async {
        await sleep(startDelay)
        while !Task.isCancelled {
            _ = await checkNow()
            await sleep(checkInterval)
        }
    }
    /// One check, as the schedule does it (or on request with `force`).
    @discardableResult
    public func checkNow(force: Bool = false) async -> GeoUpdateOutcome {
        checks += 1
        let outcome = await updater.check(force: force)
        lastOutcome = outcome
        switch outcome {
        case .installed(let month, _, _):
            let loaded = provider.reload()
            Log.notice(.config, "Geolocation database updated to \(month)\(loaded ? "" : " (could not be loaded)")")
            if loaded { await onInstalled?() }
        case .failed(let reason): Log.error(.config, "Geolocation database update failed: \(reason)")
        case .notPublished: Log.info(.config, "Geolocation database for this month is not published yet")
        case .upToDate, .notDue: break
        }
        return outcome
    }
}
