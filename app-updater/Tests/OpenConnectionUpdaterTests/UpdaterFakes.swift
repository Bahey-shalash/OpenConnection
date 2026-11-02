import CryptoKit
import FileSystemPort
import Foundation
import Synchronization
@testable import OpenConnectionUpdater

struct FakeVerifier: BundleVerifier {
    var error: UpdateError?
    func verify(candidate: URL, runningApp: URL) throws { if let error { throw error } }
}

/// "Unpacks" by copying a prepared app into the destination, so no archive tool is needed.
struct FakeUnarchiver: Unarchiver {
    var source: URL?
    func unpack(archive: URL, into destination: URL) throws {
        if let source { try FileManager.default.copyItem(at: source, to: destination.appendingPathComponent(source.lastPathComponent)) }
    }
}

/// The real file system with chosen operations made to fail: every call of a kind, or the n-th move (0-based).
final class FlakyFileSystem: FileSystem, @unchecked Sendable {
    enum Step { case swap, move, copy, list }
    var failOn: Set<Step>
    var failMoves: Set<Int>
    private let lock = NSLock()
    private var moves = 0
    private let base = LiveFileSystem()
    private let injected = FileSystemError.io("injected fault", code: 5)

    init(failOn: Set<Step> = [], failMoves: Set<Int> = []) {
        self.failOn = failOn
        self.failMoves = failMoves
    }

    func read(_ url: URL) throws(FileSystemError) -> Data { try base.read(url) }
    func exists(_ url: URL) -> Bool { base.exists(url) }
    func attributes(_ url: URL) throws(FileSystemError) -> FileAttributes { try base.attributes(url) }
    func list(_ directory: URL) throws(FileSystemError) -> [URL] {
        if failOn.contains(.list) { throw injected }
        return try base.list(directory)
    }
    func createDirectory(_ url: URL, mode: UInt16) throws(FileSystemError) { try base.createDirectory(url, mode: mode) }
    func replace(_ url: URL, with data: Data, mode: UInt16, durable: Bool) throws(FileSystemError) {
        try base.replace(url, with: data, mode: mode, durable: durable)
    }
    func copy(_ source: URL, to destination: URL) throws(FileSystemError) {
        if failOn.contains(.copy) { throw injected }
        try base.copy(source, to: destination)
    }
    func move(_ source: URL, to destination: URL) throws(FileSystemError) {
        let index = lock.withLock {
            defer { moves += 1 }
            return moves
        }
        if failOn.contains(.move) || failMoves.contains(index) { throw injected }
        try base.move(source, to: destination)
    }
    func swap(_ first: URL, _ second: URL) throws(FileSystemError) {
        if failOn.contains(.swap) { throw injected }
        try base.swap(first, second)
    }
    func moveAside(_ url: URL, suffix: String) throws(FileSystemError) -> URL? { try base.moveAside(url, suffix: suffix) }
    func remove(_ url: URL) throws(FileSystemError) { try base.remove(url) }
    func setMode(_ url: URL, mode: UInt16) throws(FileSystemError) { try base.setMode(url, mode: mode) }
}

/// Builds the apps, items and feeds the suites need. Folders come from each suite's own `ScratchFolder`.
enum Fixture {
    @discardableResult
    static func makeApp(
        in dir: URL, name: String = "OpenConnection", id: String = "org.example.openconnection",
        version: String, build: Int, marker: String = ""
    ) -> URL {
        let app = dir.appendingPathComponent("\(name).app")
        let contents = app.appendingPathComponent("Contents")
        try! FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": String(build)]
        try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try! Data((marker.isEmpty ? version : marker).utf8).write(to: contents.appendingPathComponent("marker.txt"))
        return app
    }
    static func marker(_ app: URL) -> String { String(data: try! Data(contentsOf: app.appendingPathComponent("Contents/marker.txt")), encoding: .utf8)! }

    static func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    static func item(
        version: String = "2.0", build: Int = 20, channel: Channel = .stable, minOS: String = "15.0",
        payload: Data = Data("payload".utf8), host: String = "updates.example.org"
    ) -> AppcastItem {
        AppcastItem(
            version: Version(version)!, build: build, channel: channel, minimumOS: Version(minOS)!,
            releaseNotesURL: URL(string: "https://\(host)/notes/\(version).html")!,
            downloadURL: URL(string: "https://\(host)/OpenConnection-\(version).zip")!,
            sha256: sha(payload), size: Int64(payload.count))
    }
    static func feedData(_ items: [AppcastItem], key: Curve25519.Signing.PrivateKey, date: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> Data {
        try! AppcastSigner.encode(try! AppcastSigner.sign(Appcast(generatedAt: date, items: items), with: key))
    }
}

/// Passes the first `passes` calls, then throws.
final class CountingVerifier: BundleVerifier {
    var passes: Int
    let error: UpdateError
    var calls = 0
    init(passes: Int, error: UpdateError = .codeSignatureInvalid("installed copy")) {
        self.passes = passes
        self.error = error
    }
    func verify(candidate: URL, runningApp: URL) throws {
        calls += 1
        if calls > passes { throw error }
    }
}

/// Passes every check and records each candidate it saw.
final class RecordingVerifier: BundleVerifier {
    var candidates: [URL] = []
    func verify(candidate: URL, runningApp: URL) throws { candidates.append(candidate) }
}

extension UpdateError {
    var isBundleMismatch: Bool { if case .bundleMismatch = self { true } else { false } }
    var isRolledBack: Bool { if case .rolledBack = self { true } else { false } }
    var isPreferencesUnreadable: Bool { if case .preferencesUnreadable = self { true } else { false } }
    var isPreferencesUnwritable: Bool { if case .preferencesUnwritable = self { true } else { false } }
}

/// The error an async operation throws, nil when it does not throw. A plain closure, so a non-`Sendable` controller can be used in it.
func thrown(_ body: () async throws -> Void) async -> (any Error)? {
    do {
        try await body()
        return nil
    } catch { return error }
}

/// Preferences and feed trust state in memory.
final class InMemoryPreferencesStore: PreferencesStore, FeedTrustStore {
    private let state: Mutex<(preferences: UpdatePreferences, trust: FeedTrustState)>
    init(_ initial: UpdatePreferences = UpdatePreferences()) { state = Mutex((initial, FeedTrustState())) }
    func load() -> UpdatePreferences { state.withLock { $0.preferences } }
    func save(_ p: UpdatePreferences) { state.withLock { $0.preferences = p } }
    func update(_ change: (inout UpdatePreferences) -> Void) { state.withLock { change(&$0.preferences) } }
    func loadOrThrow() throws -> UpdatePreferences { load() }
    func saveOrThrow(_ p: UpdatePreferences) throws { save(p) }
    @discardableResult
    func updateOrThrow(_ change: (inout UpdatePreferences) -> Void) throws -> UpdatePreferences {
        state.withLock {
            change(&$0.preferences)
            return $0.preferences
        }
    }
    func loadTrust() throws -> FeedTrustState { state.withLock { $0.trust } }
    func saveTrust(_ trust: FeedTrustState) throws { state.withLock { $0.trust = trust } }
}
