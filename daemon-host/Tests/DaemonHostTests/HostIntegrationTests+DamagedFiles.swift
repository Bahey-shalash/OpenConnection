import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SubscriptionUpdater
import Testing

@testable import DaemonHost

/// A start after saved files were damaged: what comes back by itself, and what is reported.
extension HostIntegrationTests {
    /// One damaged file used to stop every start, and with the service went every rule.
    @Test(
        "the daemon starts after its saved files were damaged, without a loss from the copies, or with the versions before them, and reports that",
        arguments: [true, false])
    func theDaemonStartsAfterItsFilesWereDamaged(copiesAreGood: Bool) async throws {
        let f = try await fixture(rules: [Rule(id: "first", action: .deny)])
        #expect(await f.runtime.configuration.revisions().repairs == nil)
        _ = try await f.runtime.configuration.apply(
            ConfigurationChange(expectedRevision: 1, operations: [.upsertRule(Rule(id: "second", action: .allow))]), as: .internal)
        let settingsURL = URL(fileURLWithPath: f.settings.resolvedSettingsPath)
        let store = EncryptedSettingsStore(url: settingsURL, keys: f.keys, keyIdentifier: f.settings.keyIdentifier)
        _ = try await store.save(Data(#"{"schema":1}"#.utf8), expectedRevision: nil)
        _ = try await store.save(Data(#"{"schema":1,"settings":{}}"#.utf8), expectedRevision: 1)
        for file in [URL(fileURLWithPath: f.settings.configurationPath), settingsURL] {
            try Data(contentsOf: file).prefix(100).write(to: file)
            if !copiesAreGood { try Data("bad".utf8).write(to: file.appendingPathExtension("copy")) }
        }
        let environment = HostEnvironment.quiet(clock: f.clock, network: f.network, admins: [geteuid()])
        let restarted = try await DaemonRuntime.prepare(settings: f.settings, keys: f.keys, environment: environment)
        let revisions = await restarted.configuration.revisions()
        guard !copiesAreGood else {
            #expect(revisions == ConfigurationRevisions(revision: 2, settingsRevision: 2, repairs: nil))
            #expect(await restarted.configuration.currentPolicy().rules.map(\.id) == ["first", "second"])
            return
        }
        #expect(
            revisions
                == ConfigurationRevisions(
                    revision: 1, settingsRevision: 1, repairs: StorageRepairs(rules: true, settings: true, emptiedLists: [])))
        #expect(await restarted.configuration.currentPolicy().rules.map(\.id) == ["first"])
    }

    /// The list used to block nothing until its next scheduled update, up to a day later, with a good copy of it lying on the disk.
    @Test("a list whose saved rules were damaged is put back at the start, offline when its last version is there", arguments: [true, false])
    func aDamagedListIsPutBackAtTheStart(lastVersionIsThere: Bool) async throws {
        let f = try await fixture()
        let names = list((0..<2_000).map { "ads\($0).example.com" }.joined(separator: "\n"), etag: "\"v1\"")
        f.network.reset { _ in names }
        try await #require(f.runtime.subscriptionUpdater).add(subscription)
        #expect(await f.runtime.subscriptions?.updateNow(id: "ads").applied == true)
        let lists = URL(fileURLWithPath: f.settings.configurationPath).appendingPathExtension("lists")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: lists, includingPropertiesForKeys: nil).first)
        try Data(contentsOf: file).dropLast(40).write(to: file)
        if !lastVersionIsThere { try SubscriptionStore(directory: URL(fileURLWithPath: f.settings.resolvedSubscriptionsPath)).removeLastGood(id: "ads") }

        f.network.reset { request in
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil, "a 304 would leave the list empty")
            return names
        }
        let environment = HostEnvironment.quiet(clock: f.clock, network: f.network, admins: [geteuid()])
        let restarted = try await DaemonRuntime.prepare(settings: f.settings, keys: f.keys, environment: environment)
        let damaged = StorageRepairs(rules: false, settings: false, emptiedLists: ["ads-group"])
        #expect(await restarted.configuration.revisions().repairs == damaged)
        #expect(await restarted.configuration.currentPolicy().rules.isEmpty)
        // Nothing is due for an hour, so only the start itself can bring the rules back.
        await restarted.subscriptions?.start()
        await f.clock.manual.waitForSleepers(2)
        #expect(await restarted.configuration.currentPolicy().rules.count == 2_000)
        #expect(await restarted.configuration.revisions().repairs == nil, "a list that blocks again is no longer reported")
        #expect(f.network.requestCount == (lastVersionIsThere ? 0 : 1))
        await restarted.subscriptions?.refillEmptiedLists()
        #expect(f.network.requestCount == (lastVersionIsThere ? 0 : 1), "nothing is left to do")
        await restarted.subscriptions?.stop()
    }

    /// The download at the start is not conditional, but the scheduled one after it is, and its 304 used to leave the list empty for good.
    @Test("a list lost with its last version comes back with the next update after an offline start", arguments: [true, false])
    func aListLostWithItsLastVersionComesBackAfterAnOfflineStart(lastVersionIsUnreadable: Bool) async throws {
        let f = try await fixture()
        let names = list((0..<2_000).map { "ads\($0).example.com" }.joined(separator: "\n"), etag: "\"v1\"")
        f.network.reset { _ in names }
        try await #require(f.runtime.subscriptionUpdater).add(subscription)
        #expect(await f.runtime.subscriptions?.updateNow(id: "ads").applied == true)
        let lists = URL(fileURLWithPath: f.settings.configurationPath).appendingPathExtension("lists")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: lists, includingPropertiesForKeys: nil).first)
        try Data(contentsOf: file).dropLast(40).write(to: file)
        let subscriptions = URL(fileURLWithPath: f.settings.resolvedSubscriptionsPath)
        if lastVersionIsUnreadable {
            let copies = try FileManager.default.contentsOfDirectory(at: subscriptions.appendingPathComponent("last-good"), includingPropertiesForKeys: nil)
            try Data("damaged".utf8).write(to: #require(copies.first))
        } else {
            try SubscriptionStore(directory: subscriptions).removeLastGood(id: "ads")
        }

        f.network.reset { _ in .init(status: 503) }
        let environment = HostEnvironment.quiet(clock: f.clock, network: f.network, admins: [geteuid()])
        let restarted = try await DaemonRuntime.prepare(settings: f.settings, keys: f.keys, environment: environment)
        await restarted.subscriptions?.refillEmptiedLists()
        #expect(await restarted.configuration.currentPolicy().rules.isEmpty)
        f.network.reset { $0.value(forHTTPHeaderField: "If-None-Match") == nil ? names : .init(status: 304) }
        f.clock.advance(3_601)
        await restarted.subscriptions?.runDue()
        #expect(await restarted.configuration.currentPolicy().rules.count == 2_000)
        #expect(f.network.requestCount == 2)
        f.clock.advance(3_601)
        await restarted.subscriptions?.runDue()
        #expect(f.network.requestCount == 3, "with a copy again, a 304 is enough")
    }
}
