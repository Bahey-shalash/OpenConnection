import Clocks
import FileSystemPort
import Foundation
import HTTPTransport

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
    public let store: PreferencesStore
    private let client: HTTPSClient
    private let verifier: BundleVerifier
    private let unarchiver: Unarchiver
    private let installer: AtomicInstaller
    private let fileSystem: any FileSystem
    private let clock: any WallClock

    /// The defaults for `transport`, `fileSystem` and `clock` are the live adapters; the app's composition root is the one caller
    /// that relies on them. Without an `unarchiver` the controller unpacks with ditto, using its own file system and clock.
    public init(
        configuration: UpdaterConfiguration, store: PreferencesStore,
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

    // MARK: Check

    /// - Parameter force: a user-initiated check ignores the interval and the skipped list.
    public func checkForUpdate(force: Bool = false) async throws -> CheckResult {
        // An unreadable state file stops the check: starting from defaults would forget the newest feed date.
        var prefs = try store.loadOrThrow()
        if !force, !prefs.isCheckDue(now: clock.now()) { return .notDue }
        do {
            let data = try await client.fetchFeed(configuration.feedURL)
            let cast = try AppcastVerifier.verify(data, pinned: configuration.publicKey)
            if let newest = prefs.newestFeedDate, cast.generatedAt < newest { throw UpdateError.staleFeed }
            prefs.newestFeedDate = cast.generatedAt
            prefs.lastCheck = clock.now()
            prefs.lastCheckFailed = false
            try store.saveOrThrow(prefs)  // the newer feed date must be on disk before its offer is used
            if let item = select(from: cast, prefs: prefs, ignoreSkipped: force) { return .available(item) }
            return .upToDate
        } catch {
            prefs.lastCheck = clock.now()
            prefs.lastCheckFailed = true
            store.save(prefs)
            throw error
        }
    }

    /// Newest item that is on the chosen channel, newer by build, runnable on this OS and not skipped.
    func select(from cast: Appcast, prefs: UpdatePreferences, ignoreSkipped: Bool) -> AppcastItem? {
        cast.items
            .filter { prefs.channel == .beta || $0.channel == .stable }
            .filter { $0.build > configuration.currentBuild }
            .filter { $0.minimumOS <= configuration.operatingSystem }
            .filter { ignoreSkipped || !prefs.skippedVersions.contains($0.version) }
            .max { $0.build < $1.build }
    }

    public func skip(_ version: Version) {
        var p = store.load()
        if !p.skippedVersions.contains(version) { p.skippedVersions.append(version) }
        store.save(p)
    }

    // MARK: Stage

    /// Download, hash-check, unpack, identity-check and signature-check. Nothing is installed.
    public func stage(_ item: AppcastItem) async throws -> StagedUpdate {
        guard item.build > configuration.currentBuild else {
            throw UpdateError.downgradeRefused(current: configuration.currentBuild, offered: item.build)
        }
        try URLPolicy.requireAllowed(item.downloadURL, hosts: configuration.allowedHosts)
        let dir = configuration.stagingRoot.appendingPathComponent(UUID().uuidString)
        do {
            try fileSystem.createDirectory(configuration.stagingRoot, mode: 0o755)
            try fileSystem.createDirectory(dir, mode: 0o700)
        } catch { throw UpdateError.installFailed("cannot create the staging folder: \(error)") }
        do {
            let archive = dir.appendingPathComponent("download.bin")
            try await client.download(item.downloadURL, to: archive, expectedSize: item.size, expectedSHA256: item.sha256)
            let out = dir.appendingPathComponent("unpacked")
            try fileSystem.createDirectory(out, mode: 0o755)
            try unarchiver.unpack(archive: archive, into: out)
            let app = try BundleFinder.findApp(in: out, fileSystem: fileSystem)
            let info = try BundleInfo.read(from: app)
            guard info.build == item.build, Version(info.version) == item.version else {
                throw UpdateError.bundleMismatch("bundle is \(info.version) (\(info.build)), feed says \(item.version) (\(item.build))")
            }
            guard info.build > configuration.currentBuild else {
                throw UpdateError.downgradeRefused(current: configuration.currentBuild, offered: info.build)
            }
            try requireSameAppAndSigner(app)
            return StagedUpdate(item: item, bundle: app, stagingDirectory: dir)
        } catch {
            try? fileSystem.remove(dir)
            throw error
        }
    }

    // MARK: Install

    /// Atomic replace of the running app's bundle. The signature is checked again on the installed copy.
    public func install(_ staged: StagedUpdate, over target: URL? = nil) throws -> InstallReceipt {
        let dest = target ?? configuration.runningApp
        defer { try? fileSystem.remove(staged.stagingDirectory) }
        return try installer.install(new: staged.bundle, over: dest) { [verifier, configuration] installed in
            try verifier.verify(candidate: installed, runningApp: configuration.runningApp)
        }
    }

    /// Puts the kept previous version back. The backup gets the same identity and signature admission as an update,
    /// before the swap and again on the installed copy; a refused backup leaves the installed app untouched.
    public func rollbackToPrevious(over target: URL? = nil) throws -> InstallReceipt {
        try installer.restorePrevious(
            over: target ?? configuration.runningApp,
            admit: { [self] in try requireSameAppAndSigner($0) },
            postInstallCheck: { [verifier, configuration] installed in
                try verifier.verify(candidate: installed, runningApp: configuration.runningApp)
            })
    }

    // MARK: Admission

    /// Shared by `stage` and `rollbackToPrevious`: the bundle must be this app (same identifier as the running one), and
    /// its code signature must be valid with the running app's Team ID. Version rules stay with the caller.
    func requireSameAppAndSigner(_ bundle: URL) throws {
        let info = try BundleInfo.read(from: bundle)
        let running = try BundleInfo.read(from: configuration.runningApp)
        guard info.identifier == running.identifier else {
            throw UpdateError.bundleMismatch("identifier \(info.identifier) is not \(running.identifier)")
        }
        try verifier.verify(candidate: bundle, runningApp: configuration.runningApp)
    }
}
