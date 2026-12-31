import Clocks
import FileSystemPort
import Foundation
import HTTPTransport
import Synchronization
import os

public enum CheckResult: Equatable, Sendable {
    case notDue
    case upToDate
    case available(AppcastItem)
}

public struct StagedUpdate {
    public let item: AppcastItem
    /// The verified, unpacked `.app` inside the staging directory.
    public let bundle: URL
    public let stagingDirectory: URL
}

public struct UpdaterConfiguration {
    public var feedURL: URL
    public var publicKey: PinnedKey
    /// Hosts allowed for the feed, downloads and redirects. Empty means any HTTPS host.
    public var allowedHosts: Set<String>
    public var runningApp: URL
    public var currentVersion: Version
    public var currentBuild: Int
    public var operatingSystem: Version
    public var stagingRoot: URL
    public var backupDirectory: URL
    public var limits = NetworkLimits()

    public init(
        feedURL: URL, publicKey: PinnedKey, allowedHosts: Set<String> = [], runningApp: URL,
        currentVersion: Version, currentBuild: Int, operatingSystem: Version,
        stagingRoot: URL, backupDirectory: URL
    ) {
        self.feedURL = feedURL
        self.publicKey = publicKey
        self.allowedHosts = Set(allowedHosts.map { $0.lowercased() })
        self.runningApp = runningApp
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.operatingSystem = operatingSystem
        self.stagingRoot = stagingRoot
        self.backupDirectory = backupDirectory
    }

    /// Reads version, build and OS from the running bundle and ProcessInfo.
    public static func forRunningApp(
        _ app: URL, feedURL: URL, publicKey: PinnedKey, allowedHosts: Set<String>,
        stagingRoot: URL, backupDirectory: URL
    ) throws -> UpdaterConfiguration {
        let info = try BundleInfo.read(from: app)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return UpdaterConfiguration(
            feedURL: feedURL, publicKey: publicKey, allowedHosts: allowedHosts, runningApp: app,
            currentVersion: Version(info.version) ?? Version("0")!, currentBuild: info.build,
            operatingSystem: Version("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")!,
            stagingRoot: stagingRoot, backupDirectory: backupDirectory)
    }
}

/// Orchestrates check, stage and install. All side effects (network, unpack, signature, file system, time) are injectable.
public final class UpdateController {
    public let configuration: UpdaterConfiguration
    public let store: any UpdateStateStore
    private let client: HTTPSClient
    private let verifier: any BundleVerifier
    private let unarchiver: Unarchiver
    private let installer: AtomicInstaller
    private let fileSystem: any FileSystem
    private let clock: any WallClock
    /// The names of the staging folders this controller still works with.
    private let stagingInUse = Mutex<Set<String>>([])

    /// The defaults for `transport`, `fileSystem` and `clock` are the live adapters; the app's composition root is the one caller
    /// that relies on them. Without an `unarchiver` the controller unpacks with ditto, using its own file system and clock.
    public init(
        configuration: UpdaterConfiguration, store: any UpdateStateStore,
        transport: any HTTPTransport = URLSessionTransport(userAgent: "OpenConnectionUpdater/1"),
        verifier: BundleVerifier = SecurityBundleVerifier(),
        unarchiver: Unarchiver? = nil,
        fileSystem: any FileSystem = LiveFileSystem(),
        clock: any WallClock = SystemClock()
    ) {
        self.configuration = configuration
        self.store = store
        self.client = HTTPSClient(transport: transport, allowedHosts: configuration.allowedHosts, limits: configuration.limits)
        self.verifier = verifier
        self.unarchiver = unarchiver ?? DittoUnarchiver(fileSystem: fileSystem, clock: clock)
        self.fileSystem = fileSystem
        self.clock = clock
        self.installer = AtomicInstaller(backupDirectory: configuration.backupDirectory, fileSystem: fileSystem)
    }

    /// An update has to be newer than what is at the app's path now. After an install that is no longer the build the app was launched
    /// with, and installing the same update again would replace the kept previous version with a copy of it.
    private var admission: BundleAdmission {
        let installed = (try? BundleInfo.read(from: configuration.runningApp))?.build ?? 0
        return BundleAdmission(runningApp: configuration.runningApp, currentBuild: max(configuration.currentBuild, installed), verifier: verifier)
    }

    // MARK: Check

    /// - Parameter force: a user-initiated check ignores the interval and the skipped list.
    public func checkForUpdate(force: Bool = false) async throws -> CheckResult {
        // An unreadable state file stops the check: starting from defaults would forget the newest feed date.
        let prefs = try store.loadOrThrow()
        let trust = try store.loadTrust()
        if !force, !prefs.isCheckDue(now: clock.now()) { return .notDue }
        do {
            let data = try await client.fetchFeed(configuration.feedURL)
            let cast = try AppcastVerifier.verify(data, pinned: configuration.publicKey)
            if trust.isReplay(cast.generatedAt) { throw UpdateError.staleFeed }
            try store.saveTrust(FeedTrustState(newestFeedDate: cast.generatedAt))  // the newer feed date must be on disk before its offer is used
            let checked = try store.updateOrThrow {
                $0.lastCheck = clock.now()
                $0.lastCheckFailed = false
            }
            if let item = select(from: cast, prefs: checked, ignoreSkipped: force) { return .available(item) }
            return .upToDate
        } catch {
            // A cancelled check is not a failed one: nothing is recorded, so the next one is not brought forward to the retry interval.
            if !(error is CancellationError), !Task.isCancelled {
                store.update {
                    $0.lastCheck = clock.now()
                    $0.lastCheckFailed = true
                }
            }
            throw error
        }
    }

    /// Newest item that is on the chosen channel, newer by build and runnable on this OS; nil when the person skipped that one. An older
    /// release is not offered in its place: installing looks the offer up again without the skipped list, and would find the newer one.
    func select(from cast: Appcast, prefs: UpdatePreferences, ignoreSkipped: Bool) -> AppcastItem? {
        let admission = self.admission
        let newest = cast.items
            .filter { prefs.channel == .beta || $0.channel == .stable }
            .filter { admission.isUpgrade(build: $0.build) }
            .filter { $0.minimumOS <= configuration.operatingSystem }
            .max { $0.build < $1.build }
        return newest.flatMap { ignoreSkipped || !prefs.skippedVersions.contains($0.version) ? $0 : nil }
    }

    /// Throws when the choice could not be saved, because the version would then be offered again.
    public func skip(_ version: Version) throws {
        try store.updateOrThrow { if !$0.skippedVersions.contains(version) { $0.skippedVersions.append(version) } }
    }

    // MARK: Stage

    /// Download, hash-check, unpack and admit the bundle. Nothing is installed.
    public func stage(_ item: AppcastItem) async throws -> StagedUpdate {
        let admission = self.admission
        try admission.requireUpgrade(build: item.build)
        try URLPolicy.requireAllowed(item.downloadURL, hosts: configuration.allowedHosts)
        let dir = configuration.stagingRoot.appendingPathComponent(UUID().uuidString)
        stagingInUse.withLock { _ = $0.insert(dir.lastPathComponent) }
        do {
            // Refuses a root that is a link, so what is removed below lies in the updater's own folder.
            try fileSystem.createDirectory(configuration.stagingRoot, mode: 0o755)
            removeStagingLeftovers()
            try fileSystem.createDirectory(dir, mode: 0o700)
        } catch {
            stagingInUse.withLock { _ = $0.remove(dir.lastPathComponent) }
            throw UpdateError.installFailed("cannot create the staging folder: \(error)")
        }
        do {
            let archive = dir.appendingPathComponent("download.bin")
            try await client.download(item.downloadURL, to: archive, expectedSize: item.size, expectedSHA256: item.sha256)
            let out = dir.appendingPathComponent("unpacked")
            try fileSystem.createDirectory(out, mode: 0o755)
            try unarchiver.unpack(archive: archive, into: out)
            let app = try BundleFinder.findApp(in: out, fileSystem: fileSystem)
            try admission.admit(app, as: .update(item), matching: admission.runningIdentity())
            return StagedUpdate(item: item, bundle: app, stagingDirectory: dir)
        } catch {
            discardStaging(dir)
            throw error
        }
    }

    /// Removes the staging folders of updates that never finished, because the app quit or crashed during one. Only a real folder whose name
    /// is exactly what `stage` gives one is ours. An old folder that stays must not hold up an update, so a failure is only logged.
    private func removeStagingLeftovers() {
        do {
            let inUse = stagingInUse.withLock { $0 }
            for folder in try fileSystem.list(configuration.stagingRoot) {
                let name = folder.lastPathComponent
                guard UUID(uuidString: name)?.uuidString == name, !inUse.contains(name), try fileSystem.attributes(folder).kind == .directory else { continue }
                removeStaging(folder)
            }
        } catch { Self.log.error("Old staging folders could not be looked up: \(error, privacy: .public)") }
    }

    private func discardStaging(_ folder: URL) {
        removeStaging(folder)
        stagingInUse.withLock { _ = $0.remove(folder.lastPathComponent) }
    }

    private func removeStaging(_ folder: URL) {
        do { try fileSystem.remove(folder) } catch { Self.log.error("A staging folder could not be removed: \(error, privacy: .public)") }
    }

    private static let log = Logger(subsystem: "local.openconnection", category: "update")

    // MARK: Install

    /// Atomic replace of the running app's bundle. The admission runs again on the copy about to be swapped in and on the installed copy,
    /// both times against the identity the running app had before the swap.
    public func install(_ staged: StagedUpdate, over target: URL? = nil) throws -> InstallReceipt {
        let dest = target ?? configuration.runningApp
        defer { discardStaging(staged.stagingDirectory) }
        // Read before the swap: afterwards the app's path holds the new bundle.
        let admission = self.admission
        let running = try admission.runningIdentity()
        return try installer.install(new: staged.bundle, over: dest) { [admission] in
            try admission.admit($0, as: .update(staged.item), matching: running)
        }
    }

    /// The version `rollbackToPrevious` would bring back, nil when none is kept.
    public func previousVersion() -> BundleInfo? {
        (try? installer.previous(for: configuration.runningApp)).flatMap { try? BundleInfo.read(from: $0) }
    }

    /// Puts the kept previous version back. The backup gets the same admission as an update, before the swap and again on the installed
    /// copy; a refused backup leaves the installed app untouched.
    public func rollbackToPrevious(over target: URL? = nil) throws -> InstallReceipt {
        let running = try admission.runningIdentity()
        return try installer.restorePrevious(over: target ?? configuration.runningApp) { [admission] in
            try admission.admit($0, as: .restore, matching: running)
        }
    }
}
