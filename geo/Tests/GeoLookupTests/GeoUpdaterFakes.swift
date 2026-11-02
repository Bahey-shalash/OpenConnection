import Clocks
import Foundation
import PortsTestSupport

@testable import GeoLookup

/// Serves archives by dataset month. `hang` waits on `clock` (an hour of it), so a test releases the download by advancing the clock.
final class FakeDownloader: GeoDownloading, @unchecked Sendable {
    enum Behaviour { case serve(Data), missing, fail, hang }
    private let lock = NSLock()
    private let clock: ManualClock
    private var behaviours: [String: Behaviour] = [:]
    private(set) var requested: [URL] = []
    init(clock: ManualClock) { self.clock = clock }
    func set(_ month: String, _ behaviour: Behaviour) {
        lock.lock()
        behaviours[month] = behaviour
        lock.unlock()
    }
    func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws {
        let behaviour = lock.withLock { () -> Behaviour? in
            requested.append(url)
            return behaviours[String(url.lastPathComponent.dropFirst("dbip-city-lite-".count).prefix(7))]
        }
        switch behaviour {
        case .serve(let data): try data.write(to: destination)
        case .missing, nil: throw GeoError.notFound
        case .fail: throw GeoError.downloadFailed("network")
        case .hang: try await clock.sleep(for: 3600)
        }
    }
}

/// A downloader that always serves the same archive.
struct ServingDownloader: GeoDownloading {
    let archive: Data
    func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws { try archive.write(to: destination) }
}

/// A store whose install or state write can be told to fail, over a real one (building a database needs real files).
final class FaultyStore: GeoStoring, @unchecked Sendable {
    let base: GeoDatabaseStore
    private let lock = NSLock()
    private var discarded: [URL] = []
    var failInstall = false
    var failUpdateState = false
    var discardedCount: Int { lock.withLock { discarded.count } }
    init(_ base: GeoDatabaseStore) { self.base = base }
    func state() -> GeoState { base.state() }
    func updateState(_ change: (inout GeoState) -> Void) throws {
        if failUpdateState { throw GeoError.downloadFailed("injected") }
        try base.updateState(change)
    }
    func stagingURL() -> URL { base.stagingURL() }
    func install(staged: URL, record: GeoInstallRecord) throws {
        if failInstall { throw GeoError.downloadFailed("injected") }
        try base.install(staged: staged, record: record)
    }
    func discard(_ staged: URL) {
        lock.withLock { discarded.append(staged) }
        base.discard(staged)
    }
}

extension GeoDatabaseBuilder {
    /// Decimal degrees to micro-degrees (see `DBIPCSVReader`).
    static func parseCoordinate(_ text: ArraySlice<UInt8>, limit: Int32) -> Int32? { DBIPCSVReader.parseCoordinate(text, limit: limit) }
}
