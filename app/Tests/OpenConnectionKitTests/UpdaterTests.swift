import XCTest
import CryptoKit
import PortsTestSupport
@testable import OpenConnectionKit

// MARK: updater

private final class FakeUpdater: SoftwareUpdating, @unchecked Sendable {
    private let lock = NSLock()
    var problem: String?
    var outcomes: [Result<UpdateCheckOutcome, Error>] = []
    var installResult: Result<String, Error> = .success("installed")
    private(set) var checks: [Bool] = []
    private(set) var applied: [(UpdateChannel, Bool, TimeInterval)] = []
    private var skipped: [String] = []
    var configurationProblem: String? { problem }
    func apply(channel: UpdateChannel, automatic: Bool, interval: TimeInterval) {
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
    func skip(version: String) {
        lock.lock()
        skipped.append(version)
        lock.unlock()
    }
    func skippedVersions() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return skipped
    }
    func clearSkipped() {
        lock.lock()
        skipped = []
        lock.unlock()
    }
    func install(_ offer: UpdateOffer) async throws -> String { try installResult.get() }
    func rollback() throws -> String { "rolled back" }
}

@MainActor final class UpdaterTests: XCTestCase {
    private let offer = UpdateOffer(version: "2.0", build: 20, channel: "beta", releaseNotesURL: URL(string: "https://example.org/notes"), sizeBytes: 1_000_000)
    func testBuiltInEndpointIsEmptyAndReportsNoFeed() {
        XCTAssertEqual(UpdateEndpoint.builtIn, UpdateEndpoint(feedURL: "", publicKeyBase64: "", allowedHosts: []))
        XCTAssertFalse(UpdateEndpoint.builtIn.isConfigured)
        XCTAssertTrue(UpdateEndpoint.builtIn.problem?.contains("No update feed is configured") == true)
        XCTAssertNotNil(PackageUpdater.make(endpoint: .builtIn, clock: ManualClock(), fileSystem: InMemoryFileSystem()).configurationProblem)
    }
    func testEndpointValidation() {
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertNotNil(UpdateEndpoint(feedURL: "http://example.org/a.json", publicKeyBase64: key).problem, "HTTP is refused")
        XCTAssertNotNil(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: "").problem, "a feed without a pinned key is not trusted")
        XCTAssertNotNil(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: "bm90IGEga2V5").problem)
        XCTAssertNil(UpdateEndpoint(feedURL: "https://example.org/a.json", publicKeyBase64: key).problem)
    }
    func testUnconfiguredCheckSaysSoAndNeverCallsTheUpdater() async {
        let model = AppGraph.testing()
        await model.updates.check(force: true)
        XCTAssertEqual(model.updates.statusText, model.updates.configurationProblem)
        XCTAssertNotNil(model.store.settings.update.lastChecked)
        let direct = AppGraph.testing(updater: FakeUpdater())
        XCTAssertTrue(direct.updates.isConfigured)
    }
    func testCheckPushesTheUsersChoicesAndShowsTheOffer() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(offer))]
        let model = AppGraph.testing(updater: fake)
        model.store.settings.update.channel = .beta
        model.store.settings.update.interval = UpdateInterval.weekly.rawValue
        model.store.settings.update.automaticChecks = false
        await model.updates.check(force: true)
        XCTAssertEqual(fake.checks, [true], "Check Now forces the check")
        XCTAssertEqual(fake.applied.last?.0, .beta)
        XCTAssertEqual(fake.applied.last?.1, false)
        XCTAssertEqual(fake.applied.last?.2, 604_800)
        XCTAssertEqual(model.updates.offer, offer)
        XCTAssertEqual(model.updates.statusText, "Version 2.0 is available (beta).")
        XCTAssertEqual(model.store.settings.update.lastResult, model.updates.statusText)
    }
    func testAutomaticCheckObeysTheSwitchAndIsNotForced() async {
        let fake = FakeUpdater()
        let model = AppGraph.testing(updater: fake)
        model.store.settings.update.automaticChecks = false
        await model.updates.checkIfDue()
        XCTAssertTrue(fake.checks.isEmpty)
        model.store.settings.update.automaticChecks = true
        await model.updates.checkIfDue()
        XCTAssertEqual(fake.checks, [false])
    }
    func testSkipInstallAndFailure() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(offer)), .failure(UpdateModelTestError.network)]
        let model = AppGraph.testing(updater: fake)
        await model.updates.check(force: true)
        model.updates.skipOffered()
        XCTAssertEqual(model.updates.skipped, ["2.0"])
        XCTAssertNil(model.updates.offer)
        model.updates.clearSkipped()
        XCTAssertTrue(model.updates.skipped.isEmpty)
        await model.updates.check(force: true)
        XCTAssertTrue(model.updates.statusText?.contains("The update failed") == true)
        fake.outcomes = [.success(.available(offer))]
        await model.updates.check(force: true)
        await model.updates.installOffered()
        XCTAssertEqual(model.updates.state, .installed("installed"))
        fake.outcomes = [.success(.available(offer))]
        fake.installResult = .failure(UpdateModelTestError.network)
        await model.updates.check(force: true)
        await model.updates.installOffered()
        if case .failed = model.updates.state {} else { XCTFail("expected a failure") }
        model.updates.rollback()
        XCTAssertEqual(model.updates.state, .installed("rolled back"))
    }
}

private enum UpdateModelTestError: Error { case network }
