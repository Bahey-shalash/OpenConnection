import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import SubscriptionUpdater
import Testing

@testable import DaemonHost

/// The test that sets the process-wide `ServiceLog.shared` sink: no other test of this package sets it, and the sink keeps only the
/// unreadable-store lines of the online lists, so tests running beside it in parallel cannot add to what it counts.
struct SubscriptionSchedulerTests {
    private let scratch = ScratchFolder("daemon-subs-scheduler")

    /// BUG-DMN-02: an unreadable list store is reported as such, and the scheduled pass logs it.
    @Test("an unreadable list store is reported, not taken for no lists")
    func unreadableListStoreIsReportedNotTakenForNoLists() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        _ = try await manager.add(SubscriptionHost.descriptor)
        // A directory in the file's place: a read fails with an I/O error, which is not damage and is not set aside.
        let records = URL(fileURLWithPath: h.settings.resolvedSubscriptionsPath).appendingPathComponent("subscriptions.json")
        try FileManager.default.removeItem(at: records)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: false)
        let logged = ValueRecorder<String>()
        ServiceLog.shared.setSink { category, level, text, _ in
            if category == .subscriptions, level == .error, text.contains("the list store is unreadable") { logged.add(text) }
        }
        defer { ServiceLog.shared.setSink(nil) }
        let runs = await scheduler.runDue()
        #expect(runs.isEmpty)
        #expect(logged.all.count == 1, "the scheduled pass says why nothing was updated")
        let run = await scheduler.updateNow(id: "ads")
        #expect(run.outcome == .failed("The online list store is unreadable"))
    }

    @Test("a damaged list store is set aside and reported, and a list can be added again")
    func damagedListStoreIsSetAsideAndReported() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        _ = try await manager.add(SubscriptionHost.descriptor)
        let directory = URL(fileURLWithPath: h.settings.resolvedSubscriptionsPath)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("subscriptions.json"))
        #expect(try await manager.list().isEmpty)
        #expect(try await manager.storeStatus().unreadableCopy == "subscriptions.json.unreadable")
        #expect(try Data(contentsOf: directory.appendingPathComponent("subscriptions.json.unreadable")) == Data("not json".utf8))
        _ = try await manager.add(SubscriptionHost.descriptor)
        #expect(try await manager.list().map(\.descriptor.id) == ["ads"])
        #expect(try await manager.storeStatus().unreadableCopy == nil)
    }

    /// Before, a list that could not be written was downloaded, parsed and written again every five seconds for as long as it failed.
    @Test("a write that keeps failing is retried less and less often", arguments: [(1, 5.0), (2, 10), (3, 20), (6, 160), (12, 3600), (5000, 3600)])
    func aWriteThatKeepsFailingIsRetriedLessAndLessOften(failedPasses: Int, seconds: TimeInterval) {
        #expect(SubscriptionScheduler.retryDelay(failedPasses: failedPasses, minimumGap: 5, maximum: 3600) == seconds)
    }

    /// A click on "Update Now" did nothing for a list that was not due, which is nearly always.
    @Test("a person's update asks for the list although it is not due, and still refuses one that became much smaller")
    func aPersonsUpdateDoesNotWaitForTheSchedule() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        _ = try await manager.add(SubscriptionHost.descriptor)
        let many = (0..<1000).map { "ads\($0).example.com" }.joined(separator: "\n")
        h.network.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data(many.utf8)) }
        #expect(await scheduler.runDue().map(\.applied) == [true])
        #expect(await scheduler.runDue().isEmpty, "the schedule leaves a list alone that is not due")
        #expect(h.network.requestCount == 1)
        #expect(await scheduler.updateNow(id: "ads", force: false).outcome == .updated(ruleCount: 1000))
        #expect(h.network.requestCount == 2)
        served(h)
        guard case .failed = await scheduler.updateNow(id: "ads", force: false).outcome else {
            Issue.record("the much smaller list was taken")
            return
        }
        #expect(await policy(h).rules.count == 1000)
    }

    // MARK: a list that goes away during its download

    private func served(_ h: SubscriptionHost) {
        h.network.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("ads.example.com\n".utf8)) }
    }
    private func policy(_ h: SubscriptionHost) async -> Policy { await h.runtime.configuration.currentPolicy() }

    @Test("a list removed with its rules during its download does not come back")
    func listRemovedDuringItsDownloadDoesNotComeBack() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        _ = try await manager.add(SubscriptionHost.descriptor)
        served(h)
        h.transport.meanwhile.value = { try await manager.remove(id: "ads", deleteRules: true) }
        let run = await scheduler.updateNow(id: "ads")
        #expect(run.outcome == .skipped && !run.applied && run.applyError == nil)
        #expect(h.network.requestCount == 1)
        #expect(await policy(h).rules.isEmpty)
        #expect(await policy(h).groups?.contains { $0.id == "ads-group" } != true)
        #expect(try await manager.list().isEmpty)
    }

    @Test("a list switched off during its download keeps the rules it had")
    func listSwitchedOffDuringItsDownloadKeepsTheRulesItHad() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        _ = try await manager.add(SubscriptionHost.descriptor)
        served(h)
        h.transport.meanwhile.value = { _ = try await manager.setActive(id: "ads", active: false) }
        let run = await scheduler.updateNow(id: "ads")
        #expect(run.outcome == .skipped && !run.applied)
        #expect(await policy(h).rules.isEmpty)
        // Switched on again, it is still due and is fetched.
        h.transport.meanwhile.value = nil
        _ = try await manager.setActive(id: "ads", active: true)
        #expect(await scheduler.runDue().map(\.applied) == [true])
        #expect(await policy(h).rules.count == 1)
    }

    /// `SubscriptionManager.remove` deletes the group first and the list after it: an update that writes between the two still finds the list.
    @Test("a group deleted during the download is not created again by it")
    func groupDeletedDuringTheDownloadIsNotCreatedAgainByIt() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        let configuration = h.runtime.configuration
        _ = try await manager.add(SubscriptionHost.descriptor)
        served(h)
        h.transport.meanwhile.value = {
            let revision = await configuration.currentConfiguration().revision
            try await configuration.apply(
                ConfigurationChange(expectedRevision: revision, operations: [.deleteGroup(id: "ads-group", deleteRules: true)]), as: .internal)
        }
        let run = await scheduler.updateNow(id: "ads")
        #expect(run.outcome == .skipped && !run.applied && run.applyError == nil)
        #expect(await policy(h).groups?.contains { $0.id == "ads-group" } != true)
        // The list itself was not removed, so its next update fills the group again.
        h.transport.meanwhile.value = nil
        #expect(await scheduler.runDue().map(\.applied) == [true])
        #expect(await policy(h).rules.count == 1)
    }

    // MARK: who switched a rule

    private static let teamList = SubscriptionDescriptor(
        id: "team", url: "https://lists.example.com/team.lsrules", kind: .ruleGroup, groupID: "team-group")

    /// A rule group naming `hosts`, those in `off` switched off; `ok.example` is allowed and every other one denied.
    private func serveTeam(_ h: SubscriptionHost, _ hosts: [String], off: Set<String>) {
        let rules = hosts.map { host in
            let action = host == "ok.example" ? "allow" : "deny"
            let disabled = off.contains(host) ? #","disabled":true"# : ""
            return #"{"action":"\#(action)","process":"any","remote-domains":"\#(host)"\#(disabled)}"#
        }
        let body = #"{"name":"Team","rules":[\#(rules.joined(separator: ","))]}"#
        h.network.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8)) }
    }

    /// What the person does with a rule's switch.
    private func setSwitch(_ h: SubscriptionHost, _ host: String, to enabled: Bool) async throws {
        let configuration = h.runtime.configuration
        let current = await configuration.currentConfiguration()
        let rule = try #require(current.configuration.policy.rules.first { $0.destination?.value == host })
        try await configuration.apply(
            ConfigurationChange(expectedRevision: current.revision, operations: [.setRuleEnabled(id: rule.id, enabled: enabled)]), as: .internal)
    }

    private func switchedOn(_ h: SubscriptionHost) async -> Set<String> {
        Set(await policy(h).rules.filter { $0.enabled != false }.compactMap(\.destination?.value))
    }

    /// The service used to keep every switched-off rule off, which undid what the updater had switched on again.
    @Test("a publisher can switch a rule on again, but not an allow rule, and what the person switched stays as they left it")
    func updateKeepsThePersonsSwitchesAndFollowsThePublishers() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        _ = try await manager.add(Self.teamList)
        let hosts = ["pub.example", "mine.example", "during.example", "ok.example"]

        serveTeam(h, hosts, off: ["pub.example", "ok.example"])
        #expect(await scheduler.updateNow(id: "team", force: false).applied)
        #expect(await switchedOn(h) == ["mine.example", "during.example"])
        try await setSwitch(h, "mine.example", to: false)

        serveTeam(h, hosts, off: ["mine.example"])
        h.transport.meanwhile.value = { try await setSwitch(h, "during.example", to: false) }
        #expect(await scheduler.updateNow(id: "team", force: false).applied)
        h.transport.meanwhile.value = nil
        #expect(await switchedOn(h) == ["pub.example"])

        serveTeam(h, hosts, off: [])
        await scheduler.updateNow(id: "team", force: false)
        #expect(await switchedOn(h) == ["pub.example"], "the person's two stay off, and an allow rule waits for the person")

        // Switched on by the person while the download is under way, it stays on, and afterwards too.
        serveTeam(h, hosts, off: ["ok.example"])
        h.transport.meanwhile.value = { try await setSwitch(h, "ok.example", to: true) }
        await scheduler.updateNow(id: "team", force: false)
        h.transport.meanwhile.value = nil
        #expect(await switchedOn(h) == ["pub.example", "ok.example"])
        serveTeam(h, hosts, off: [])
        await scheduler.updateNow(id: "team", force: false)
        #expect(await switchedOn(h) == ["pub.example", "ok.example"])
    }

    @Test("a switch made while downloaded rules are held back is kept when they are written")
    func switchMadeWhileRulesAreHeldBackIsKept() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        _ = try await manager.add(Self.teamList)
        serveTeam(h, ["mine.example"], off: [])
        #expect(await scheduler.updateNow(id: "team", force: false).applied)
        func lock(_ on: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: h.folder.path)
        }
        defer { try? lock(false) }
        try lock(true)
        serveTeam(h, ["mine.example", "new.example"], off: [])
        #expect(await scheduler.updateNow(id: "team", force: false).applyError != nil)
        try lock(false)
        try await setSwitch(h, "mine.example", to: false)
        #expect(await scheduler.updateNow(id: "team", force: false).applied)
        #expect(h.network.requestCount == 1, "the held rules were written, not downloaded again")
        #expect(await switchedOn(h) == ["new.example"])
    }

    @Test("rules held back are not written once a newer version of the list is on its way")
    func heldRulesDoNotReplaceANewerVersion() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        for id in ["first", "second"] {
            _ = try await manager.add(
                SubscriptionDescriptor(id: id, url: "https://lists.example.com/\(id).txt", kind: .blocklist, groupID: id, updateIntervalSeconds: 3600))
        }
        func serve(_ host: String) {
            h.network.reset { _ in .init(status: 200, headers: ["Content-Type": "text/plain"], body: Data("\(host)\n".utf8)) }
        }
        @Sendable func hosts(_ group: String) async -> [String] {
            await h.runtime.configuration.currentPolicy().rules.rules(inGroup: group).compactMap(\.destination?.value)
        }
        serve("old.example.com")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.folder.path) }
        for id in ["first", "second"] { #expect(await scheduler.updateNow(id: id).applyError != nil) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.folder.path)

        // The person asks for the second list anew, and the retry of both comes during that download.
        serve("new.example.com")
        let retry = LockedBox<Task<[SubscriptionScheduler.Run], Never>?>(nil)
        h.transport.meanwhile.value = {
            retry.value = Task { await scheduler.runDue() }
            while await hosts("first").isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        }
        #expect(await scheduler.updateNow(id: "second").applied)
        let runs = try #require(await retry.value?.value)
        #expect(runs.map(\.subscriptionID) == ["first"], "the second one belongs to the update that was under way")
        #expect(await hosts("first") == ["old.example.com"])
        #expect(await hosts("second") == ["new.example.com"])
    }

    // MARK: the service stops

    /// The history is written after the schedulers stopped, and macOS waits for a service a minute only.
    @Test("a service that stops does not wait for a list that is still being downloaded", arguments: [false, true])
    func stopEndsADownload(askedFor: Bool) async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let manager = try #require(h.runtime.subscriptionManager)
        let scheduler = try #require(h.runtime.subscriptions)
        served(h)
        for id in ["ads", "more"] {
            _ = try await manager.add(
                SubscriptionDescriptor(id: id, url: "https://lists.example.com/\(id).txt", kind: .blocklist, groupID: id, updateIntervalSeconds: 3600))
        }
        let (downloading, stopped) = (Occurrence(), Occurrence())
        let clock = h.clock.manual
        h.transport.meanwhile.value = {
            downloading.fulfill()
            try await clock.sleep(for: 120)
        }
        let asked = askedFor ? Task { _ = await scheduler.updateNow(id: "ads") } : nil
        if !askedFor { await scheduler.start() }
        await downloading.wait()
        let stop = Task {
            await scheduler.stop()
            await asked?.value
            stopped.fulfill()
        }
        await stopped.wait()
        h.transport.meanwhile.value = nil
        h.clock.advance(120)
        await stop.value

        #expect(await scheduler.updateNow(id: "more").outcome == .failed("The service is stopping"))
        #expect(h.network.requestCount == 0, "no other list was begun")
        for list in try await manager.list() {
            #expect(list.lastError == nil, "a cancelled download is no failure of its list")
            #expect(list.consecutiveFailures == 0)
        }
    }

    // MARK: a clock that was ahead

    @Test("a pass made while the clock was ahead does not hold the next one back")
    func passMadeWhileTheClockWasAheadDoesNotHoldTheNextOneBack() async throws {
        let h = try await SubscriptionHost.make(in: scratch)
        let scheduler = try #require(h.runtime.subscriptions)
        served(h)
        let right = h.clock.now
        h.clock.advance(30 * 86_400)
        await scheduler.runDue()
        h.clock.manual.setWallClock(to: right)
        try await #require(h.runtime.subscriptionUpdater).add(
            SubscriptionConfig(id: "ads", url: SubscriptionHost.descriptor.url, kind: .blocklist, groupID: "ads-group", updateInterval: 3600))
        await scheduler.start()
        await h.clock.manual.waitForSleepers(2)
        h.clock.advance(HostPolicy.subscriptionMinimumGap)
        await h.clock.manual.waitForSleepers(2)
        #expect(h.network.requestCount == 1)
        await scheduler.stop()
    }
}
