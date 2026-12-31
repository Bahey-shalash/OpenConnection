import FileSystemPort
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SubscriptionUpdater
import Synchronization
import Testing

@testable import DaemonHost

/// A service that crashed several times in a row, from the files it finds to what it reports.
extension HostIntegrationTests {
    /// The next start of the host after the ones before it ended without a word.
    private func next(_ f: Fixture) async throws -> (runtime: DaemonRuntime, starts: StartGuard) {
        let program = try #require(Bundle.main.executableURL)
        let starts = StartGuard(
            settingsFile: f.folder.appendingPathComponent("settings.json"), program: program, boot: "boot", fileSystem: LiveFileSystem(),
            clock: f.clock.manual)
        starts.begin()
        var environment = HostEnvironment.quiet(clock: f.clock, network: f.network, admins: [geteuid()])
        environment.starts = starts
        return (try await DaemonRuntime.prepare(settings: f.settings, keys: f.keys, environment: environment), starts)
    }
    private func change(_ f: Fixture, _ operations: ConfigurationOperation..., settings: String...) async throws {
        let configuration = f.runtime.configuration
        for operation in operations {
            _ = try await configuration.apply(
                ConfigurationChange(expectedRevision: await configuration.revisions().revision, operations: [operation]), as: .internal)
        }
        for json in settings {
            let revision = await configuration.revisions().settingsRevision
            try await configuration.updateSettings(SettingsChange(expectedRevision: revision, data: Data(json.utf8)), as: .internal)
        }
    }

    @Test("after two crashes the last change is taken back once, told, and kept aside")
    func theLastChangeIsTakenBack() async throws {
        let f = try await fixture(rules: [Rule(id: "first", action: .deny)])
        try await change(
            f, .upsertRule(Rule(id: "second", action: .allow)), settings: #"{"schema":1}"#, #"{"schema":1,"settings":{"general":{"allowApplePrograms":false}}}"#
        )
        for _ in 0..<2 { #expect(await (try next(f)).runtime.configuration.revisions().repairs == nil) }
        let third = try await next(f)
        let told = StorageRepairs(rules: true, settings: true, emptiedLists: [], afterCrashes: true)
        #expect(await third.runtime.configuration.revisions() == ConfigurationRevisions(revision: 1, settingsRevision: 1, repairs: told))
        #expect(await third.runtime.configuration.currentPolicy().rules.map(\.id) == ["first"])
        #expect(FileManager.default.fileExists(atPath: f.settings.configurationPath + ".damaged"))
        // It crashes again: the next start says the same and takes nothing more back.
        _ = try await third.runtime.configuration.apply(
            ConfigurationChange(expectedRevision: 1, operations: [.upsertRule(Rule(id: "third", action: .deny))]), as: .internal)
        let fourth = try await next(f)
        #expect(await fourth.runtime.configuration.revisions() == ConfigurationRevisions(revision: 2, settingsRevision: 1, repairs: told))
        #expect(await fourth.runtime.configuration.currentPolicy().rules.map(\.id) == ["first", "third"])
        fourth.starts.takeBack()
    }

    /// Two times Force Quit must not cost a person a rule the service has long run with.
    @Test("a change that a lasting start has read stays, and the long lists are left out at once", .timeLimit(.minutes(1)))
    func aProvenChangeStays() async throws {
        let f = try await fixture(rules: [Rule(id: "first", action: .deny)])
        let names = list((0..<2_000).map { "ads\($0).example.com" }.joined(separator: "\n"), etag: "\"v1\"")
        f.network.reset { _ in names }
        try await #require(f.runtime.subscriptionUpdater).add(subscription)
        #expect(await f.runtime.subscriptions?.updateNow(id: "ads").applied == true)
        try await change(
            f, .upsertRule(Rule(id: "second", action: .allow)), settings: #"{"schema":1}"#, #"{"schema":1,"settings":{"general":{"allowApplePrograms":false}}}"#
        )
        try await last(next(f).starts, f)
        // Also after one that was ended on purpose in between, and a crash.
        try await next(f).starts.takeBack()
        for _ in 0..<2 { #expect(await (try next(f)).runtime.configuration.revisions().repairs == nil) }
        let third = try await next(f).runtime.configuration
        #expect(
            await third.revisions().repairs == StorageRepairs(rules: false, settings: false, emptiedLists: [], afterCrashes: true, pausedLists: ["ads-group"]))
        #expect(await third.currentPolicy().rules.map(\.id) == ["first", "second"])
    }

    @Test("a change made after the last lasting start is taken back, and what that start has read is not", .timeLimit(.minutes(1)))
    func aChangeSinceTheLastingStartIsTakenBack() async throws {
        let f = try await fixture(rules: [Rule(id: "first", action: .deny)])
        try await change(
            f, .upsertRule(Rule(id: "second", action: .allow)), settings: #"{"schema":1}"#, #"{"schema":1,"settings":{"general":{"allowApplePrograms":false}}}"#
        )
        try await last(next(f).starts, f)
        try await change(f, .upsertRule(Rule(id: "third", action: .allow)))
        for _ in 0..<2 { _ = try await next(f) }
        let third = try await next(f).runtime.configuration
        #expect(await third.revisions().repairs == StorageRepairs(rules: true, settings: false, emptiedLists: [], afterCrashes: true))
        #expect(await third.currentPolicy().rules.map(\.id) == ["first", "second"])
    }

    /// Lets the start last for a minute.
    private func last(_ starts: StartGuard, _ f: Fixture) async throws {
        let lasted = Mutex(false)
        let sleepers = f.clock.manual.sleeperCount
        starts.runs { lasted.withLock { $0 = true } }
        await f.clock.manual.waitForSleepers(sleepers + 1)
        f.clock.advance(StartGuard.lastingTime)
        while !lasted.withLock({ $0 }) { await Task.yield() }
    }

    @Test("settings that mean the same to the service stay, and nobody is told to check them")
    func whatOnlyTheAppUsesStays() async throws {
        let f = try await fixture(rules: [Rule(id: "first", action: .deny)])
        let looks = #"{"schema":1,"settings":{"general":{"showMenuBarExtra":false}}}"#
        try await change(f, settings: #"{"schema":1}"#, looks)
        for _ in 0..<4 {
            let configuration = try await next(f).runtime.configuration
            #expect(await configuration.revisions() == ConfigurationRevisions(revision: 1, settingsRevision: 2))
        }
    }

    @Test("Block Everything and Block mode are not taken back")
    func whatIsClosedStaysClosed() async throws {
        let f = try await fixture(rules: [Rule(id: "first", action: .deny)])
        try await change(f, .setOperationMode(.silentDeny), settings: #"{"schema":1}"#, #"{"schema":1,"settings":{"general":{"blockAllTraffic":true}}}"#)
        for _ in 0..<4 {
            let runtime = try await next(f).runtime
            #expect(await runtime.configuration.enforcedSettings().blockAllTraffic)
            #expect(await runtime.configuration.currentPolicy().mode == .silentDeny)
            #expect(await runtime.configuration.revisions().repairs == nil, "nothing is out of force")
        }
    }

    @Test("after three crashes long lists stay off until the next start or a person's update, and the schedule leaves them alone")
    func longListsStayOff() async throws {
        let f = try await fixture(rules: [Rule(id: "mine", action: .deny)])
        let names = list((0..<2_000).map { "ads\($0).example.com" }.joined(separator: "\n"), etag: "\"v1\"")
        f.network.reset { _ in names }
        try await #require(f.runtime.subscriptionUpdater).add(subscription)
        #expect(await f.runtime.subscriptions?.updateNow(id: "ads").applied == true)
        try await change(f, .upsertRule(Rule(id: "last change", action: .allow)))
        for _ in 0..<3 { _ = try await next(f) }
        let careful = try await next(f).runtime
        let configuration = careful.configuration
        #expect(await configuration.revisions().repairs?.pausedLists == ["ads-group"])
        #expect(await configuration.currentPolicy().rules.map(\.id) == ["mine"])
        f.clock.advance(3_601)
        #expect(await careful.subscriptions?.runDue().isEmpty == true)
        _ = try await configuration.apply(
            ConfigurationChange(expectedRevision: await configuration.revisions().revision, operations: [.setRuleEnabled(id: "mine", enabled: false)]),
            as: .internal)
        // Nobody asked for the list, and it is all there at the next ordinary start.
        let ordinary = HostEnvironment.quiet(clock: f.clock, network: f.network, admins: [geteuid()])
        let after = try await DaemonRuntime.prepare(settings: f.settings, keys: f.keys, environment: ordinary)
        #expect(await after.configuration.currentPolicy().rules.count == 2_001)
        #expect(await after.configuration.revisions().repairs == nil)
        // Or at once, when a person updates it.
        #expect(await careful.subscriptions?.updateNow(id: "ads").applied == true)
        #expect(await configuration.currentPolicy().rules.count == 2_001)
        #expect(await configuration.revisions().repairs?.pausedLists?.isEmpty != false)
    }
}
