import Clocks
import CryptoKit
import Foundation
import ConnectionHistory
import FileSystemPort

/// Injectable I/O boundary for orderly archive checkpoints. Production uses the encrypted store.
public protocol HistoryCheckpointWriter: Sendable {
    func save(history: ConnectionHistoryStore, to url: URL, using key: SymmetricKey) async throws
}
public struct EncryptedHistoryCheckpointWriter: HistoryCheckpointWriter {
    public init() {}
    public func save(history: ConnectionHistoryStore, to url: URL, using key: SymmetricKey) async throws {
        try await history.saveEncrypted(to: url, using: key)
    }
}

/// Saves the connection history to its encrypted archive: on request, on a schedule while the host runs, and once more at shutdown.
/// Every admitted checkpoint finishes before the final one starts, and nothing is admitted after `close`.
actor HistoryCheckpointer {
    private let history: ConnectionHistoryStore
    private let key: SymmetricKey
    private let writer: any HistoryCheckpointWriter
    private let boundary: LocalStorageBoundary
    private let url: URL
    private let clock: any WallClock
    private var loop: Task<Void, Never>?
    private var closed = false
    private var activeCheckpoints = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(
        history: ConnectionHistoryStore, key: SymmetricKey, writer: any HistoryCheckpointWriter, boundary: LocalStorageBoundary, url: URL,
        clock: any WallClock
    ) {
        self.history = history
        self.key = key
        self.writer = writer
        self.boundary = boundary
        self.url = url
        self.clock = clock
    }

    /// Starts the schedule: one checkpoint every `interval` seconds until `close`.
    func start(every interval: TimeInterval) {
        let clock = clock
        loop = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                await self.checkpointOnSchedule()
            }
        }
    }

    /// One checkpoint now. Refused once the checkpointer is closed.
    func flush() async throws {
        guard !closed else { throw DaemonHostError.lifecycle("Daemon stopped") }
        activeCheckpoints += 1
        defer {
            activeCheckpoints -= 1
            if activeCheckpoints == 0 {
                let ready = waiters
                waiters.removeAll()
                for continuation in ready { continuation.resume() }
            }
        }
        try await write()
    }

    /// Stops the schedule and admits no more checkpoints. Checkpoints already admitted run on.
    func close() {
        closed = true
        loop?.cancel()
        loop = nil
    }

    /// The final checkpoint: waits for every admitted one to finish, then writes. Call after `close` and after everything that feeds the history
    /// has drained.
    func finish() async throws {
        if activeCheckpoints > 0 {
            await withCheckedContinuation { waiters.append($0) }
        }
        try await write()
    }

    private func checkpointOnSchedule() async {
        guard !closed else { return }
        do { try await flush() } catch {
            FileHandle.standardError.write(Data("OpenConnection: encrypted history checkpoint failed; archive was not replaced.\n".utf8))
        }
    }

    private func write() async throws {
        try boundary.validateFile(url, required: false)
        try await writer.save(history: history, to: url, using: key)
    }
}
