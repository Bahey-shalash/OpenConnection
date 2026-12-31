import Foundation
import OpenConnectionUpdater
@testable import OpenConnectionKit

/// A software updater that answers from a script: the outcomes of the next checks, the result of an install, and a record of what it was asked.
final class FakeUpdater: SoftwareUpdating, @unchecked Sendable {
    private let lock = NSLock()
    var problem: String?
    var outcomes: [Result<UpdateCheckOutcome, Error>] = []
    var installResult: Result<String, Error> = .success("installed")
    /// Set to make saving a choice fail.
    var saveFailure: (any Error)?
    private(set) var checks: [Bool] = []
    private(set) var applied: [(UpdateChannel, Bool, TimeInterval)] = []
    private var skipped: [String] = []
    var configurationProblem: String? { problem }
    func apply(channel: UpdateChannel, automatic: Bool, interval: TimeInterval) throws {
        if let saveFailure { throw saveFailure }
        lock.lock()
        applied.append((channel, automatic, interval))
        lock.unlock()
    }
    func check(force: Bool) async throws -> UpdateCheckOutcome {
        let next: Result<UpdateCheckOutcome, Error> = lock.withLock {
            checks.append(force)
            return outcomes.isEmpty ? .success(.upToDate) : outcomes.removeFirst()
        }
        return try next.get()
    }
    func skip(version: String) throws {
        if let saveFailure { throw saveFailure }
        lock.lock()
        skipped.append(version)
        lock.unlock()
    }
    func skippedVersions() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return skipped
    }
    func clearSkipped() throws {
        if let saveFailure { throw saveFailure }
        lock.lock()
        skipped = []
        lock.unlock()
    }
    func install(_ offer: UpdateOffer) async throws -> String { try installResult.get() }
    var previous: String?
    func previousVersion() -> String? { previous }
    func rollback() throws -> String { "rolled back" }
}

enum UpdateModelTestError: Error { case network }
