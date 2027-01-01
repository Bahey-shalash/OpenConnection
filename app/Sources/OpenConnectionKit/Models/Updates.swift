import Clocks
import FileSystemPort
import Foundation
import Observation
import OpenConnectionUpdater

/// The one place that says where updates come from. There is no real feed yet, so every field is empty and the
/// Update pane says "no update feed configured". A release build fills these in (or a test passes its own).
public struct UpdateEndpoint: Equatable, Sendable {
    /// HTTPS address of the signed appcast. Empty: no feed.
    public var feedURL: String
    /// Base64 of the raw Ed25519 public key printed by `make-appcast keygen`. Empty: no key pinned.
    public var publicKeyBase64: String
    /// Hosts allowed for the feed, downloads and redirects. Empty means any HTTPS host.
    public var allowedHosts: [String]
    public init(feedURL: String = "", publicKeyBase64: String = "", allowedHosts: [String] = []) {
        self.feedURL = feedURL
        self.publicKeyBase64 = publicKeyBase64
        self.allowedHosts = allowedHosts
    }
    /// The values built into this app.
    public static let builtIn = UpdateEndpoint(feedURL: "", publicKeyBase64: "", allowedHosts: [])

    public var isConfigured: Bool { problem == nil }
    /// Why the endpoint cannot be used, or nil.
    public var problem: String? {
        if feedURL.trimmingCharacters(in: .whitespaces).isEmpty {
            return tr("This copy of OpenConnection cannot check for updates. Download new versions yourself.")
        }
        guard let url = URL(string: feedURL), url.scheme?.lowercased() == "https", url.host != nil else {
            return tr("Updates are off because their web address is not secure. It must start with https.")
        }
        if publicKeyBase64.trimmingCharacters(in: .whitespaces).isEmpty {
            return tr("This copy of OpenConnection cannot tell whether an update is genuine, so it does not look for updates.")
        }
        if (try? PinnedKey(base64: publicKeyBase64)) == nil { return tr("The key that shows updates are genuine is damaged. Download OpenConnection again.") }
        return nil
    }
}

public struct UpdateOffer: Equatable, Sendable, Identifiable {
    public var version: String, build: Int, channel: String
    public var releaseNotesURL: URL?, sizeBytes: Int64
    public var id: String { "\(version)-\(build)" }
    public init(version: String, build: Int, channel: String = "stable", releaseNotesURL: URL? = nil, sizeBytes: Int64 = 0) {
        self.version = version
        self.build = build
        self.channel = channel
        self.releaseNotesURL = releaseNotesURL
        self.sizeBytes = sizeBytes
    }
}
public enum UpdateCheckOutcome: Equatable, Sendable { case notDue, upToDate, available(UpdateOffer) }

public enum UpdateInterval: Double, CaseIterable, Identifiable, Sendable {
    case hourly = 3600, daily = 86400, weekly = 604800
    public var id: Double { rawValue }
    public var title: String {
        switch self {
        case .hourly: tr("Every hour")
        case .daily: tr("Every day")
        case .weekly: tr("Every week")
        }
    }
}

/// What the Update pane needs from an updater. The real one wraps `OpenConnectionUpdater`; tests use fakes.
public protocol SoftwareUpdating: Sendable {
    /// Nil when checks can run, otherwise the reason they cannot.
    var configurationProblem: String? { get }
    /// Hands the user's choices to the updater before a check. This, `skip` and `clearSkipped` throw when the choice could not be saved.
    func apply(channel: UpdateChannel, automatic: Bool, interval: TimeInterval) throws
    func check(force: Bool) async throws -> UpdateCheckOutcome
    func skip(version: String) throws
    func skippedVersions() -> [String]
    func clearSkipped() throws
    /// Downloads, verifies and installs. Returns what to tell the user.
    func install(_ offer: UpdateOffer) async throws -> String
    func rollback() throws -> String
    /// The version `rollback` would bring back, nil when none is kept.
    func previousVersion() -> String?
}

extension SoftwareUpdating {
    public func previousVersion() -> String? { nil }
}

/// Used when no feed exists. Every operation says so; nothing touches the network.
public struct UnconfiguredUpdater: SoftwareUpdating {
    public let reason: String
    public init(reason: String = tr("This copy of OpenConnection cannot check for updates. Download new versions yourself.")) { self.reason = reason }
    public var configurationProblem: String? { reason }
    public func apply(channel: UpdateChannel, automatic: Bool, interval: TimeInterval) {}
    public func check(force: Bool) async throws -> UpdateCheckOutcome { throw StoreError.invalid(reason) }
    public func skip(version: String) {}
    public func skippedVersions() -> [String] { [] }
    public func clearSkipped() {}
    public func install(_ offer: UpdateOffer) async throws -> String { throw StoreError.invalid(reason) }
    public func rollback() throws -> String { throw StoreError.invalid(reason) }
}

/// The real updater: a thin adapter over `UpdateController`. The controller keeps its own state (last check, newest feed
/// date, skipped versions) in a small JSON file; the app's settings own channel, interval and automatic checks.
public final class PackageUpdater: SoftwareUpdating {
    private let reference: UpdateControllerReference
    private let store: any PreferencesStore
    private var controller: UpdateController { reference.controller }

    public init(controller: UpdateController, store: any PreferencesStore) {
        reference = UpdateControllerReference(controller: controller)
        self.store = store
    }

    /// Builds the updater for the running app, or an `UnconfiguredUpdater` when the endpoint is empty or unusable.
    public static func make(
        endpoint: UpdateEndpoint = .builtIn, appURL: URL = Bundle.main.bundleURL, supportDirectory: URL? = nil, clock: any WallClock,
        fileSystem: any FileSystem
    ) -> any SoftwareUpdating {
        if let problem = endpoint.problem { return UnconfiguredUpdater(reason: problem) }
        guard let url = URL(string: endpoint.feedURL), let key = try? PinnedKey(base64: endpoint.publicKeyBase64) else { return UnconfiguredUpdater() }
        let support =
            supportDirectory
            ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("OpenConnection")
        do {
            let configuration = try UpdaterConfiguration.forRunningApp(
                appURL, feedURL: url, publicKey: key, allowedHosts: Set(endpoint.allowedHosts),
                stagingRoot: support.appendingPathComponent("Updates/staging"), backupDirectory: support.appendingPathComponent("Updates/previous"))
            let store = FilePreferencesStore(url: support.appendingPathComponent("Updates/updates.json"), fileSystem: fileSystem)
            return PackageUpdater(controller: UpdateController(configuration: configuration, store: store, fileSystem: fileSystem, clock: clock), store: store)
        } catch { return UnconfiguredUpdater(reason: tr("This copy of the app cannot be updated: %@", errorText(error))) }
    }

    public var configurationProblem: String? { nil }
    public func apply(channel: UpdateChannel, automatic: Bool, interval: TimeInterval) throws {
        try store.updateOrThrow {
            $0.channel = channel == .beta ? .beta : .stable
            $0.automaticChecks = automatic
            $0.checkInterval = interval
        }
    }
    public func check(force: Bool) async throws -> UpdateCheckOutcome {
        switch try await controller.checkForUpdate(force: force) {
        case .notDue: return .notDue
        case .upToDate: return .upToDate
        case .available(let item):
            return .available(
                UpdateOffer(
                    version: item.version.description, build: item.build, channel: item.channel.rawValue, releaseNotesURL: item.releaseNotesURL,
                    sizeBytes: item.size))
        }
    }
    public func skip(version: String) throws { if let v = Version(version) { try controller.skip(v) } }
    public func skippedVersions() -> [String] { store.load().skippedVersions.map(\.description) }
    public func clearSkipped() throws { try store.updateOrThrow { $0.skippedVersions = [] } }
    public func install(_ offer: UpdateOffer) async throws -> String {
        // The offer is looked up again so a stale button cannot install something the signed feed no longer lists.
        guard case .available(let item) = try await controller.checkForUpdate(force: true), item.version.description == offer.version, item.build == offer.build
        else {
            throw UpdateError.malformedFeed(tr("the feed no longer offers version %@", offer.version))
        }
        let stagedUpdate = try await controller.stage(item)
        let receipt = try controller.install(stagedUpdate)
        return tr("Version %@ is installed. Quit and reopen OpenConnection to use it.", "\(receipt.installed.version)")
    }
    public func previousVersion() -> String? { controller.previousVersion()?.version }
    public func rollback() throws -> String {
        let receipt = try controller.rollbackToPrevious()
        return tr("Version %@ is back. Quit and reopen OpenConnection to use it.", "\(receipt.installed.version)")
    }
}

/// State behind the Update pane.
@MainActor @Observable public final class UpdateModel {
    public enum State: Equatable, Sendable {
        case idle, checking, upToDate, notDue
        case available(UpdateOffer)
        case installing(String)
        case installed(String)
        case failed(String)
    }
    public private(set) var state: State = .idle
    public private(set) var skipped: [String] = []
    /// The version "Go Back" would bring back, as last looked up.
    public private(set) var previousVersion: String?
    private var updater: any SoftwareUpdating
    private let store: RuleStore
    private var running = false

    /// The feed's numbers come without their trailing zeros, so release 2.0 arrives as "2". For text only: the updater knows it by what arrived.
    static func written(_ version: String, like current: String?) -> String {
        let parts = version.split(separator: "-", maxSplits: 1)
        guard let numbers = parts.first else { return version }
        let count = numbers.split(separator: ".").count
        let wanted = max(2, current?.split(separator: "-").first?.split(separator: ".").count ?? 0)
        let full = numbers + String(repeating: ".0", count: max(0, wanted - count))
        return parts.count > 1 ? "\(full)-\(parts[1])" : String(full)
    }
    func written(_ version: String) -> String {
        Self.written(version, like: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    public init(store: RuleStore, updater: any SoftwareUpdating) {
        self.store = store
        self.updater = updater
        skipped = updater.skippedVersions()
    }
    public var isConfigured: Bool { updater.configurationProblem == nil }
    public var configurationProblem: String? { updater.configurationProblem }
    public var isBusy: Bool { if case .checking = state { true } else if case .installing = state { true } else { false } }
    public var offer: UpdateOffer? { if case .available(let o) = state { o } else { nil } }

    /// One line for the pane.
    public var statusText: String? {
        switch state {
        case .idle: configurationProblem
        case .checking: tr("Checking for updates…")
        case .upToDate: tr("OpenConnection is up to date.")
        case .notDue: tr("No check was due.")
        case .available(let o):
            o.channel == "beta" ? tr("Version %@ is available (beta).", written(o.version)) : tr("Version %@ is available.", written(o.version))
        case .installing(let m): m
        case .installed(let m): m
        case .failed(let m): m
        }
    }
    public func lookForPrevious() { previousVersion = updater.previousVersion() }
    func push() throws {
        let s = store.settings.update
        try updater.apply(channel: s.channel, automatic: s.automaticChecks, interval: s.interval)
    }
    private func record(_ message: String?) {
        store.settings.update.lastChecked = store.now
        store.settings.update.lastResult = message
    }

    /// Check Now (`force`) ignores the interval and the skipped list; a scheduled check obeys both.
    public func check(force: Bool = true) async {
        if let problem = configurationProblem {
            state = .idle
            if force { record(problem) }
            return
        }
        // A scheduled look has nothing to add to a version that only waits for the restart.
        if !force, case .installed = state { return }
        guard !running else { return }
        running = true
        defer { running = false }
        let before = state
        state = .checking
        do {
            try push()
            switch try await updater.check(force: force) {
            // Nobody asked, so there is nothing to say: what the pane shows stays.
            case .notDue: state = force ? .notDue : before
            case .upToDate:
                state = .upToDate
                record(statusText)
            case .available(let o):
                state = .available(o)
                record(statusText)
            }
        } catch {
            state = .failed(Self.describe(error))
            record(statusText)
            // An offer from an earlier look still stands: installing checks it again.
            if !force, case .available = before { state = before }
        }
        skipped = updater.skippedVersions()
    }
    /// Called at launch and then periodically: runs only when automatic checks are on and the interval has passed.
    public func checkIfDue() async { if store.settings.update.automaticChecks { await check(force: false) } }

    public func skipOffered() {
        guard let o = offer else { return }
        do {
            try updater.skip(version: o.version)
            state = .idle
            store.settings.update.lastResult = tr("Version %@ will be skipped.", written(o.version))
        } catch { state = .failed(Self.describe(error)) }
        skipped = updater.skippedVersions()
    }
    public func clearSkipped() {
        do { try updater.clearSkipped() } catch { state = .failed(Self.describe(error)) }
        skipped = updater.skippedVersions()
    }
    public func installOffered() async {
        guard let o = offer, !running else { return }
        running = true
        defer { running = false }
        state = .installing(tr("Downloading and checking version %@…", written(o.version)))
        do {
            state = .installed(try await updater.install(o))
            lookForPrevious()
            record(statusText)
        } catch {
            state = .failed(Self.describe(error))
            record(statusText)
        }
    }
    public func rollback() {
        do {
            state = .installed(try updater.rollback())
            lookForPrevious()
            record(statusText)
        } catch { state = .failed(Self.describe(error)) }
    }
    static func describe(_ error: Error) -> String {
        if let e = error as? StoreError, case .invalid(let m) = e { return m }
        return errorText(error)
    }
}
