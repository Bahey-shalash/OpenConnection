import Clocks
import Foundation

/// Fetches one file over HTTPS into `destination`. The daemon supplies a URLSession implementation; tests supply fakes.
/// Implementations must refuse redirects away from `GeoSource.allowedDownloadHost`, throw `GeoError.notFound` for HTTP 404 and stop at `maximumBytes`.
public protocol GeoDownloading: Sendable {
    func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws
}

public struct GeoUpdatePolicy: Sendable {
    /// Sanity floors for a new dataset. The real one has about 3.6 million IPv4 and 4.2 million IPv6 ranges.
    public var minimumIPv4Ranges = 1_000_000
    public var minimumIPv6Ranges = 500_000
    /// A new dataset with fewer than this fraction of the installed ranges is refused as implausible.
    public var minimumFractionOfInstalled = 0.5
    public var maximumDownloadBytes: Int64 = 400_000_000
    public var retryAfterFailure: TimeInterval = 6 * 3600
    public var retryWhenNotPublished: TimeInterval = 24 * 3600
    public init() {}
}

public enum GeoUpdateOutcome: Equatable, Sendable {
    /// The installed dataset is for the current month.
    case upToDate(month: String)
    /// A previous attempt was recent; try again after `retryAt`.
    case notDue(retryAt: Date)
    case installed(month: String, fileSHA256: String, sourceSHA256: String)
    /// This month's file is not on the server yet (DB-IP publishes at the start of the month).
    case notPublished
    case failed(String)
}

/// Monthly update procedure. HTTPS from the DB-IP host only; the archive's SHA-256 is recorded; the new database is built beside the
/// current one, validated completely, and only then swapped in. Any failure leaves the installed database untouched.
public actor GeoDatabaseUpdater {
    private let store: any GeoStoring
    private let downloader: any GeoDownloading
    private let clock: any WallClock
    private let policy: GeoUpdatePolicy
    private let log: @Sendable (String) -> Void
    private var running = false
    /// The attempt and failure fields of the state when the store could not write them (CC-GEO-02), so the retry delay still holds.
    private var unwritten: GeoState?

    /// `clock` defaults to the live one so the daemon's root can pass its own.
    public init(
        store: any GeoStoring, downloader: any GeoDownloading, clock: any WallClock = SystemClock(), policy: GeoUpdatePolicy = GeoUpdatePolicy(),
        log: @escaping @Sendable (String) -> Void = GeoLog.standard
    ) {
        self.log = log
        self.store = store
        self.downloader = downloader
        self.clock = clock
        self.policy = policy
    }

    /// "YYYY-MM" in UTC.
    public static func month(of date: Date, offset: Int = 0) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let shifted = calendar.date(byAdding: .month, value: offset, to: date) ?? date
        let parts = calendar.dateComponents([.year, .month], from: shifted)
        return String(format: "%04d-%02d", parts.year ?? 1970, parts.month ?? 1)
    }

    /// Whether `check()` would try anything now.
    public func isDue() -> Bool {
        let now = clock.now()
        let state = currentState()
        if state.installed?.datasetMonth == Self.month(of: now) { return false }
        return retryAt(state: state, now: now) == nil
    }

    /// The end of the wait after the last attempt, nil when it is over. An attempt later than `now` was stamped by a clock that ran ahead,
    /// and waiting from there would hold updates back until the real time catches up, so there is no wait.
    private func retryAt(state: GeoState, now: Date) -> Date? {
        guard let attempt = state.lastAttemptAt, attempt <= now else { return nil }
        let wait = state.lastFailure == Self.notPublishedMessage ? policy.retryWhenNotPublished : policy.retryAfterFailure
        let at = attempt.addingTimeInterval(wait)
        return at > now ? at : nil
    }
    static let notPublishedMessage = "dataset not published yet"

    private func currentState() -> GeoState {
        var state = store.state()
        if let unwritten {
            state.lastAttemptAt = unwritten.lastAttemptAt
            state.lastFailureAt = unwritten.lastFailureAt
            state.lastFailure = unwritten.lastFailure
        }
        return state
    }

    private func note(_ change: (inout GeoState) -> Void) {
        do {
            try store.updateState(change)
            unwritten = nil
        } catch {
            log("The geolocation update state could not be saved; the retry delay is kept in memory")
            var kept = currentState()
            change(&kept)
            unwritten = kept
        }
    }

    /// - Parameter force: ignore the monthly schedule and the retry delay (a person asked).
    public func check(force: Bool = false) async -> GeoUpdateOutcome {
        guard !running else { return .failed("an update is already running") }
        running = true
        defer { running = false }
        let now = clock.now()
        let state = currentState()
        let month = Self.month(of: now)
        if !force {
            if state.installed?.datasetMonth == month { return .upToDate(month: month) }
            if let at = retryAt(state: state, now: now) { return .notDue(retryAt: at) }
        }
        note { $0.lastAttemptAt = now }
        var months = [month]
        let previousMonth = Self.month(of: now, offset: -1)
        if (state.installed?.datasetMonth ?? "") < previousMonth { months.append(previousMonth) }
        var anyNotFound = false
        for candidate in months {
            if !force, let installed = state.installed?.datasetMonth, installed >= candidate { continue }
            switch await attempt(month: candidate, installed: state.installed, now: now) {
            case .success(let outcome):
                unwritten?.lastFailure = nil
                unwritten?.lastFailureAt = nil
                return outcome
            case _ where Task.isCancelled: return cancelled(previousAttempt: state.lastAttemptAt)
            case .notFound: anyNotFound = true
            case .failure(let message):
                record(failure: message, at: now)
                return .failed(message)
            }
        }
        if anyNotFound {
            record(failure: Self.notPublishedMessage, at: now)
            return .notPublished
        }
        return .upToDate(month: state.installed?.datasetMonth ?? month)
    }

    private enum Attempt { case success(GeoUpdateOutcome), notFound, failure(String) }

    /// A cancelled check is not a failed one: nothing is recorded and the next one is not delayed.
    private func cancelled(previousAttempt: Date?) -> GeoUpdateOutcome {
        note { $0.lastAttemptAt = previousAttempt }
        return .failed("cancelled")
    }

    private func record(failure: String, at date: Date) {
        note {
            $0.lastAttemptAt = date
            $0.lastFailure = failure
            $0.lastFailureAt = date
        }
    }

    private func attempt(month: String, installed: GeoInstallRecord?, now: Date) async -> Attempt {
        guard let url = GeoSource.downloadURL(month: month), GeoSource.isAllowedDownload(url) else { return .failure("refused download address") }
        let archive = store.stagingURL()
        let built = store.stagingURL()
        defer {
            store.discard(archive)
            store.discard(built)
        }
        do {
            try await downloader.download(url, to: archive, maximumBytes: policy.maximumDownloadBytes)
        } catch GeoError.notFound { return .notFound } catch { return .failure("download failed: \(Self.describe(error))") }
        let limits = policy
        let sourceURL = url.absoluteString
        do {
            let (metadata, content) = try await Self.build(
                archive: archive, sourceURL: sourceURL, month: month, builtAt: now, to: built, installed: installed, limits: limits)
            try Task.checkCancellation()
            let record = GeoInstallRecord(
                datasetMonth: month, sourceURL: sourceURL, sourceSHA256: metadata.sourceSHA256, fileSHA256: content, installedAt: now,
                ipv4Ranges: metadata.ipv4Ranges, ipv6Ranges: metadata.ipv6Ranges)
            try store.install(staged: built, record: record)
            return .success(.installed(month: month, fileSHA256: content, sourceSHA256: metadata.sourceSHA256))
        } catch { return .failure("update refused: \(Self.describe(error))") }
    }

    /// Builds and validates the database. It is CPU and memory heavy (about 12 s and a few hundred MB for the real dataset), so it runs
    /// off the actor, as a child task: a cancelled check stops it (DIP-GEO-03).
    private static func build(
        archive: URL, sourceURL: String, month: String, builtAt: Date, to built: URL, installed: GeoInstallRecord?, limits: GeoUpdatePolicy
    ) async throws -> (GeoMetadata, String) {
        try await withThrowingTaskGroup(of: (GeoMetadata, String).self) { group in
            group.addTask(priority: .utility) {
                let metadata = try GeoArchive.buildDatabase(
                    fromGzipCSV: archive, sourceURL: sourceURL, datasetMonth: month, builtAt: builtAt, to: built)
                try Task.checkCancellation()
                let database = try GeoDatabase(contentsOf: built)
                try database.validateDeeply()
                guard database.ipv4Ranges >= limits.minimumIPv4Ranges, database.ipv6Ranges >= limits.minimumIPv6Ranges else {
                    throw GeoError.notPlausible("too few ranges")
                }
                if let installed {
                    let floor = limits.minimumFractionOfInstalled
                    guard Double(database.ipv4Ranges) >= floor * Double(installed.ipv4Ranges),
                        Double(database.ipv6Ranges) >= floor * Double(installed.ipv6Ranges)
                    else { throw GeoError.notPlausible("much smaller than the installed dataset") }
                }
                return (metadata, database.contentSHA256)
            }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private static func describe(_ error: Error) -> String { (error as? GeoError).map { "\($0)" } ?? String(describing: type(of: error)) }
}
