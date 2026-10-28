import Foundation
import PolicyService
import GeoLookup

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

/// HTTPS download of one file from the DB-IP host. Refuses every redirect (the file is served directly), anything but 200, and anything
/// larger than the limit, which it notices from the headers and again while the bytes arrive.
public struct URLSessionGeoDownloader: GeoDownloading {
    /// Tests inject URLProtocol stubs here. Production passes nil.
    public var protocolClasses: [AnyClass]?
    public var requestTimeout: TimeInterval = 60
    public var totalTimeout: TimeInterval = 1_800
    public init(protocolClasses: [AnyClass]? = nil) { self.protocolClasses = protocolClasses }

    public func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws {
        guard GeoSource.isAllowedDownload(url) else { throw GeoError.downloadRefused("only https://\(GeoSource.allowedDownloadHost) is allowed") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = totalTimeout
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        var request = URLRequest(url: url)
        request.setValue("OpenConnection-GeoUpdater/1", forHTTPHeaderField: "User-Agent")
        let collector = DownloadCollector(maximumBytes: maximumBytes, destination: destination)
        let session = URLSession(configuration: configuration, delegate: collector, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        let failure: GeoError? = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<GeoError?, Never>) in collector.start(task, continuation) }
        } onCancel: {
            task.cancel()
        }
        if let failure {
            try? FileManager.default.removeItem(at: destination)
            throw failure
        }
    }
}

private final class DownloadCollector: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let maximumBytes: Int64
    private let destination: URL
    private let lock = NSLock()
    private var continuation: CheckedContinuation<GeoError?, Never>?
    private var failure: GeoError?
    private var moved = false
    init(maximumBytes: Int64, destination: URL) {
        self.maximumBytes = maximumBytes
        self.destination = destination
    }
    func start(_ task: URLSessionDownloadTask, _ continuation: CheckedContinuation<GeoError?, Never>) {
        lock.withLock { self.continuation = continuation }
        task.resume()
    }
    private func fail(_ error: GeoError, cancel task: URLSessionTask?) {
        lock.withLock { if failure == nil { failure = error } }
        task?.cancel()
    }
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        fail(.downloadRefused("redirect refused"), cancel: task)
        completionHandler(nil)
    }
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maximumBytes || totalBytesExpectedToWrite > maximumBytes {
            fail(.downloadRefused("larger than \(maximumBytes) bytes"), cancel: downloadTask)
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse else {
            fail(.downloadFailed("no HTTP response"), cancel: nil)
            return
        }
        guard http.statusCode == 200 else {
            fail(http.statusCode == 404 ? .notFound : .downloadFailed("HTTP status \(http.statusCode)"), cancel: nil)
            return
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: location.path)[.size]) as? NSNumber)?.int64Value ?? 0
        guard size <= maximumBytes else {
            fail(.downloadRefused("larger than \(maximumBytes) bytes"), cancel: nil)
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            lock.withLock { moved = true }
        } catch { fail(.downloadFailed("file could not be stored"), cancel: nil) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (waiting, result): (CheckedContinuation<GeoError?, Never>?, GeoError?) = lock.withLock {
            let waiting = continuation
            continuation = nil
            var result = failure
            if result == nil, let error { result = .downloadFailed((error as? URLError).map { "network error \($0.code.rawValue)" } ?? "network error") }
            if result == nil, !moved { result = .downloadFailed("no data") }
            return (waiting, result)
        }
        waiting?.resume(returning: result)
    }
}

/// Runs `GeoDatabaseUpdater` in the background: the first check shortly after start, then every `checkInterval`. The updater itself decides
/// whether anything is due (monthly), so most checks do nothing and touch no network. Original design.
public actor GeoUpdateScheduler {
    private let updater: GeoDatabaseUpdater
    private let provider: GeoDatabaseProvider
    private let timer: any ServiceTimer
    private let clock: ServiceClock
    private let startDelay: TimeInterval
    private let checkInterval: TimeInterval
    private var loop: Task<Void, Never>?
    private var sleeper: Task<Void, Never>?
    private var onInstalled: (@Sendable () async -> Void)?
    public private(set) var lastOutcome: GeoUpdateOutcome?
    public private(set) var checks = 0

    public init(
        updater: GeoDatabaseUpdater, provider: GeoDatabaseProvider, clock: @escaping ServiceClock = { Date() }, timer: (any ServiceTimer)? = nil,
        startDelay: TimeInterval = 120, checkInterval: TimeInterval = 6 * 3600
    ) {
        self.updater = updater
        self.provider = provider
        self.clock = clock
        self.timer = timer ?? SystemServiceTimer(clock: clock)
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
        let timer = timer
        let deadline = clock().addingTimeInterval(seconds)
        let task = Task<Void, Never> { _ = try? await timer.sleep(until: deadline) }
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
