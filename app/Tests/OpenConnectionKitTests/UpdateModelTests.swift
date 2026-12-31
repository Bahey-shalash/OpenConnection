import Foundation
import Testing

@testable import OpenConnectionKit

/// The update model: what it asks the updater, what it shows of the answer, and what the user can do with an offer.
@MainActor struct UpdateModelTests {
    private let offer = UpdateOffer(version: "2.0", build: 20, channel: "beta", releaseNotesURL: URL(string: "https://example.org/notes"), sizeBytes: 1_000_000)

    @Test("the version that going back would bring is known before anything is done")
    func theVersionToGoBackToIsNamed() {
        let fake = FakeUpdater()
        let model = AppGraph.testing(updater: fake)
        model.updates.lookForPrevious()
        #expect(model.updates.previousVersion == nil, "nothing is offered without a kept copy")
        fake.previous = "1.4"
        model.updates.lookForPrevious()
        #expect(model.updates.previousVersion == "1.4")
        fake.previous = "2.0"
        model.updates.rollback()
        #expect(model.updates.previousVersion == "2.0", "after going back, the kept copy is the one left behind")
    }

    /// The feed's versions lose their trailing zeros on the way here: release 2.0 arrives as "2".
    @Test(
        "a version is written at least as fully as the running one",
        arguments: [
            ("2", "1.4", "2.0"), ("0.2", "0.1.0", "0.2.0"), ("2", nil, "2.0"), ("1.4-beta.2", "1.3.1", "1.4.0-beta.2"), ("1.2.3.1", "1.0", "1.2.3.1")
        ] as [(String, String?, String)])
    func versionIsWrittenAsFullyAsTheRunningOne(arrived: String, running: String?, shown: String) {
        #expect(UpdateModel.written(arrived, like: running) == shown)
    }

    @Test("an offered release is named with its zero")
    func offeredReleaseIsNamedWithItsZero() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(UpdateOffer(version: "2", build: 30)))]
        let model = AppGraph.testing(updater: fake)
        await model.updates.check(force: true)
        #expect(model.updates.statusText == "Version 2.0 is available.")
        model.updates.skipOffered()
        #expect(model.store.settings.update.lastResult == "Version 2.0 will be skipped.")
        #expect(model.updates.skipped == ["2"], "what is skipped is what the feed calls it")
    }

    @Test("an unconfigured check says so and never calls the updater")
    func unconfiguredCheckSaysSoAndNeverCallsTheUpdater() async {
        let model = AppGraph.testing()
        await model.updates.check(force: true)
        #expect(model.updates.statusText == model.updates.configurationProblem)
        #expect(model.store.settings.update.lastChecked != nil)
        let direct = AppGraph.testing(updater: FakeUpdater())
        #expect(direct.updates.isConfigured)
    }

    @Test("a check passes on the user's choices and shows the offer")
    func checkPassesOnTheUsersChoicesAndShowsTheOffer() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(offer))]
        let model = AppGraph.testing(updater: fake)
        model.store.settings.update.channel = .beta
        model.store.settings.update.interval = UpdateInterval.weekly.rawValue
        model.store.settings.update.automaticChecks = false
        await model.updates.check(force: true)
        #expect(fake.checks == [true], "Check Now forces the check")
        #expect(fake.applied.last?.0 == .beta)
        #expect(fake.applied.last?.1 == false)
        #expect(fake.applied.last?.2 == 604_800)
        #expect(model.updates.offer == offer)
        #expect(model.updates.statusText == "Version 2.0 is available (beta).")
        #expect(model.store.settings.update.lastResult == model.updates.statusText)
    }

    @Test("an automatic check obeys the switch and is not forced")
    func automaticCheckObeysTheSwitchAndIsNotForced() async {
        let fake = FakeUpdater()
        let model = AppGraph.testing(updater: fake)
        model.store.settings.update.automaticChecks = false
        await model.updates.checkIfDue()
        #expect(fake.checks.isEmpty)
        model.store.settings.update.automaticChecks = true
        await model.updates.checkIfDue()
        #expect(fake.checks == [false])
    }

    /// The offer, or the word that a restart is due, left the page as soon as the app looked by itself again.
    @Test("an automatic check that has nothing new leaves what the page shows")
    func automaticCheckWithNothingNewLeavesWhatThePageShows() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(offer)), .success(.notDue), .failure(UpdateModelTestError.network)]
        let model = AppGraph.testing(updater: fake)
        await model.updates.check(force: true)
        await model.updates.checkIfDue()
        #expect(model.updates.offer == offer, "the check was not due")
        await model.updates.checkIfDue()
        #expect(model.updates.offer == offer, "the server could not be reached this time")
        await model.updates.installOffered()
        fake.outcomes = [.success(.available(offer))]
        await model.updates.checkIfDue()
        #expect(model.updates.state == .installed("installed"), "it still waits for the restart")
    }

    @Test("a choice that could not be saved is reported and not claimed")
    func aChoiceThatCouldNotBeSavedIsReported() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(offer))]
        let model = AppGraph.testing(updater: fake)
        await model.updates.check(force: true)
        fake.saveFailure = UpdateModelTestError.network
        model.updates.skipOffered()
        #expect(model.updates.skipped.isEmpty)
        #expect(model.updates.statusText?.contains("Something went wrong") == true)
        #expect(model.store.settings.update.lastResult?.contains("will be skipped") != true)
        await model.updates.check(force: true)
        #expect(fake.checks == [true], "no check runs with another channel than the one chosen")
        #expect(model.updates.statusText?.contains("Something went wrong") == true)
        fake.saveFailure = nil
        await model.updates.check(force: true)
        #expect(model.updates.statusText == "OpenConnection is up to date.")
        fake.saveFailure = UpdateModelTestError.network
        model.updates.clearSkipped()
        #expect(model.updates.statusText?.contains("Something went wrong") == true)
    }

    @Test("an offer can be skipped or installed, a failure is shown and the update can be rolled back")
    func offerCanBeSkippedOrInstalledAFailureIsShownAndTheUpdateCanBeRolledBack() async {
        let fake = FakeUpdater()
        fake.outcomes = [.success(.available(offer)), .failure(UpdateModelTestError.network)]
        let model = AppGraph.testing(updater: fake)
        await model.updates.check(force: true)
        model.updates.skipOffered()
        #expect(model.updates.skipped == ["2.0"])
        #expect(model.updates.offer == nil)
        model.updates.clearSkipped()
        #expect(model.updates.skipped.isEmpty)
        await model.updates.check(force: true)
        #expect(model.updates.statusText?.contains("Something went wrong") == true)
        fake.outcomes = [.success(.available(offer))]
        await model.updates.check(force: true)
        await model.updates.installOffered()
        #expect(model.updates.state == .installed("installed"))
        fake.outcomes = [.success(.available(offer))]
        fake.installResult = .failure(UpdateModelTestError.network)
        await model.updates.check(force: true)
        await model.updates.installOffered()
        if case .failed = model.updates.state {} else { Issue.record("expected a failure") }
        model.updates.rollback()
        #expect(model.updates.state == .installed("rolled back"))
    }
}
