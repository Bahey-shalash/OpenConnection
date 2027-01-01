import CryptoKit
import FileSystemPort
import Foundation
import Synchronization

/// A build of a program: the code hash of its executable, and when it was first seen connecting.
public struct ProgramBuild: Codable, Equatable, Sendable {
    public var codeHash: Data
    public var firstSeen: Int64
    public init(codeHash: Data, firstSeen: Int64) {
        self.codeHash = codeHash
        self.firstSeen = firstSeen
    }
}

/// Which builds of each program made connections, so that what changed after an update can be told. It names programs, so it follows the
/// recording switch and the erase like the rest of the history. An unchanged program costs one look into a dictionary and no write.
public final class ProgramBuildLog: Sendable {
    private struct Document: Codable {
        static let schemaVersion = 1
        var schema: Int
        var programs: [String: [ProgramBuild]]
    }
    private struct State {
        var programs: [String: [ProgramBuild]] = [:]
        var recording = true
        /// When the first build that is not on disk yet was noted, or the first one the file still has was forgotten.
        var unsavedSince: Int64?
    }
    static let maximumPrograms = 2_000
    /// Builds kept of one program, the latest ones. A program under development gets a new one with every compile.
    static let maximumBuilds = 8
    /// How long a write that failed waits for the next try, in seconds.
    static let retryDelay: Int64 = 60
    private static let authenticated = Data("OpenConnection.ProgramBuilds\u{0}1".utf8)

    private let state: Mutex<State>
    private let url: URL
    private let key: SymmetricKey
    private let fileSystem: any FileSystem
    /// Whether the file could not be read. The log then begins anew, and its next save replaces the file: it is a help, not a record worth
    /// stopping for.
    public let foundDamage: Bool

    public init(directory: URL, key: SymmetricKey, fileSystem: any FileSystem) {
        url = directory.appendingPathComponent("programs.builds")
        self.key = key
        self.fileSystem = fileSystem
        var initial = State()
        var damaged = false
        if fileSystem.exists(url) {
            do {
                let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: fileSystem.read(url)), using: key, authenticating: Self.authenticated)
                let document = try JSONDecoder().decode(Document.self, from: plain)
                guard document.schema == Document.schemaVersion else { throw TrafficStatsError.corrupt("program builds") }
                initial.programs = document.programs
            } catch { damaged = true }
        }
        foundDamage = damaged
        state = Mutex(initial)
    }

    /// Notes that a build of `program` connected, and returns whether it is new. `saveBuildsNoted(upTo:)` writes it later, away from the
    /// connection's path. A build lost before that is noted again at its next connection.
    @discardableResult
    public func note(program: String, codeHash: Data, at time: Int64) -> Bool {
        state.withLock { state in
            guard state.recording, state.programs[program]?.last?.codeHash != codeHash else { return false }
            var builds = state.programs[program] ?? []
            // Two copies of a program that run side by side take turns: going back to a known build is no update.
            guard !builds.contains(where: { $0.codeHash == codeHash }) else { return false }
            if builds.isEmpty, state.programs.count >= Self.maximumPrograms { Self.makeRoom(&state.programs) }
            builds.append(ProgramBuild(codeHash: codeHash, firstSeen: time))
            state.programs[program] = builds.suffix(Self.maximumBuilds)
            state.unsavedSince = state.unsavedSince ?? time
            return true
        }
    }
    /// The programs whose build changed longest ago leave first.
    private static func makeRoom(_ programs: inout [String: [ProgramBuild]]) {
        let oldest = programs.sorted { ($0.value.last?.firstSeen ?? 0, $0.key) < ($1.value.last?.firstSeen ?? 0, $1.key) }.prefix(maximumPrograms / 10)
        for (program, _) in oldest { programs.removeValue(forKey: program) }
    }

    /// The times at which another build of `program` took over from one seen before, oldest first.
    public func updates(of program: String) -> [ProgramBuild] { state.withLock { Array(($0.programs[program] ?? []).dropFirst()) } }

    /// When the first build that is not on disk yet was noted; nil while all are.
    public var unsavedSince: Int64? { state.withLock { $0.unsavedSince } }

    public func setRecording(_ on: Bool) { state.withLock { $0.recording = on } }

    /// Writes the log when a build noted at `time` or before is not on disk yet. After a write that failed the builds still wait, for a later
    /// `time`: an unchanged program notes nothing again, so this is the only thing that brings them to disk.
    public func saveBuildsNoted(upTo time: Int64) throws {
        guard state.withLock({ $0.unsavedSince.map { $0 <= time } ?? false }) else { return }
        do {
            try save()
        } catch {
            let (retry, overflow) = time.addingReportingOverflow(Self.retryDelay)
            state.withLock { $0.unsavedSince = $0.unsavedSince ?? (overflow ? time : retry) }
            throw error
        }
    }
    public func save() throws {
        let programs = state.withLock { state in
            state.unsavedSince = nil
            return state.programs
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plain = try encoder.encode(Document(schema: Document.schemaVersion, programs: programs))
        guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: Self.authenticated).combined else {
            throw TrafficStatsError.corrupt("program builds")
        }
        try fileSystem.replace(url, with: sealed, mode: 0o600, durable: false)
    }

    /// Forgets all programs but `kept` in memory; the file follows like a build noted at `time`.
    public func forget(allBut kept: Set<String>, at time: Int64) {
        state.withLock { state in
            let count = state.programs.count
            state.programs = state.programs.filter { kept.contains($0.key) }
            if state.programs.count < count { state.unsavedSince = min(state.unsavedSince ?? time, time) }
        }
    }
    /// Forgets every program, in memory and on disk.
    public func erase() throws {
        state.withLock {
            $0.programs = [:]
            $0.unsavedSince = nil
        }
        try fileSystem.remove(url)
    }
}
