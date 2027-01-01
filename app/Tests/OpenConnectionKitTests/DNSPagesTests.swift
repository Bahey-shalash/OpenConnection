import Clocks
import Foundation
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// What the DNS pages do with a name, and how their lists hold still.
@MainActor @Suite(.publicSuffixList)
struct DNSPagesTests {
    private func graph(listing lines: String = "ads.example.com\n") throws -> AppGraph {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        _ = try graph.store.repository.importBlocklist(Data(lines.utf8), name: "Ads")
        return graph
    }

    @Test("allowing a site leaves it out of the lists once, however often it is asked, and undo takes it back")
    func allowingASiteIsOneExceptionAndCanBeUndone() throws {
        let graph = try graph()
        let repository = graph.store.repository
        let rules = repository.rules.count
        #expect(repository.siteAccess(of: "ads.example.com") == .open)
        try DNSSiteActions.allow(["ads.example.com"], in: repository, history: graph.history)
        try DNSSiteActions.allow(["ads.example.com"], in: repository, history: graph.history)
        #expect(repository.siteAccess(of: "ADS.example.com") == .allowed)
        #expect(repository.allowedSites.count == 1)
        #expect(repository.rules.count == rules, "no rule is added")
        #expect(graph.history.said != nil)
        graph.history.undo()
        #expect(repository.siteAccess(of: "ads.example.com") == .open)
    }

    @Test("a bar chart has a scale of its own with room for the mark beyond its longest bar", arguments: [nil, 0, 0.4, 1, 6, 12_345] as [Double?])
    func barChartsLeaveRoomForTheirMarks(longest: Double?) {
        let scale = DNSDashboardView.room(beyond: longest)
        #expect(scale.lowerBound == 0)
        #expect(scale.upperBound >= (longest ?? 0) * 1.15 && scale.upperBound > 0)
    }

    @Test("a site allowed in one list is not called allowed where another list blocks it, so it can be allowed there too")
    func aListThatHasNoExceptionStillBlocks() throws {
        let graph = try graph()
        let repository = graph.store.repository
        try DNSSiteActions.allow(["ads.example.com"], in: repository, history: graph.history)
        let later = try graph.store.importBlocklist(Data("ads.example.com\n".utf8), name: "Later").group.id
        let blocking = try #require(repository.rules(inGroup: later).first).id
        #expect(repository.siteAccess(of: "ads.example.com", blockedBy: blocking) == .open)
        try DNSSiteActions.allow(["ads.example.com"], in: repository, history: graph.history)
        #expect(repository.siteAccess(of: "ads.example.com", blockedBy: blocking) == .allowed)
    }

    @Test("blocking a site puts it on My Blocklist and can be undone")
    func blockingASiteCanBeUndone() throws {
        let graph = try graph()
        let repository = graph.store.repository
        try DNSSiteActions.block(["tracker.example.org"], in: repository, history: graph.history)
        #expect(repository.siteAccess(of: "tracker.example.org") == .blocked)
        #expect(repository.siteAccess(of: "a.tracker.example.org") == .blocked)
        graph.history.undo()
        #expect(repository.siteAccess(of: "tracker.example.org") == .open)
    }

    @Test("blocking a site in a profile that leaves My Blocklist out does not say that it is blocked", arguments: ["tracker.example.org", "ads.example.com"])
    func blockingWhileTheProfileLeavesTheListOut(site: String) throws {
        let graph = try graph()
        let repository = graph.store.repository
        let list = try repository.myBlocklist().id
        let travel = try graph.profiles.create(name: "Travel", mode: .silentAllow, networks: [])
        try repository.setGroup(list, disabled: true, inProfile: travel.id)
        try DNSSiteActions.block([site], in: repository, history: graph.history)
        let blocked = try #require(graph.history.said?.text)
        #expect(blocked.contains(site) && repository.siteAccess(of: site) == .blocked, "the profile is not on")
        graph.history.undo()
        repository.activeProfileID = travel.id
        try DNSSiteActions.block([site], in: repository, history: graph.history)
        let onAnotherList = site == "ads.example.com"
        #expect(graph.history.said?.text == (onAnotherList ? blocked : tr("Not blocked while the profile “%@” is on", "Travel")))
        #expect(repository.siteAccess(of: site) == .open)
    }

    @Test("another list counts as blocking a site only while it does not leave the site out", arguments: [true, false])
    func blockingWhileTheOtherListLeavesTheSiteOut(holdsInThisProfile: Bool) throws {
        let graph = try graph()
        let repository = graph.store.repository
        let site = "ads.example.com"
        let list = try repository.myBlocklist().id
        let travel = try graph.profiles.create(name: "Travel", mode: .silentAllow, networks: [])
        let home = try graph.profiles.create(name: "Home", mode: .silentAllow, networks: [])
        try repository.setGroup(list, disabled: true, inProfile: travel.id)
        try repository.allowSite(site, includesSubdomains: false, profiles: [holdsInThisProfile ? travel.id : home.id])
        repository.activeProfileID = travel.id
        try DNSSiteActions.block([site], in: repository, history: graph.history)
        let blocked = String(format: tr("Blocked %@ for every app. It is in Sites You Blocked."), site)
        #expect(graph.history.said?.text == (holdsInThisProfile ? tr("Not blocked while the profile “%@” is on", "Travel") : blocked))
    }

    @Test("a site is not said to be blocked for every app while a stronger rule lets one reach it")
    func blockingSaysWhenAnAppStillGetsThrough() throws {
        let graph = try graph()
        let repository = graph.store.repository
        var mail = domainRule(.allow, "mail.example.org", process: "/Applications/Mail.app/Contents/MacOS/Mail")
        mail.priority = RulePriority.extraHigh
        try repository.add(mail)
        let problem = tr("Another rule still allows %@.", "mail.example.org")
        try DNSSiteActions.block(["mail.example.org"], in: repository, history: graph.history)
        #expect(graph.history.said?.text == problem)
        #expect(graph.history.said?.offersUndo == true)
        try DNSSiteActions.block(["mail.example.org"], in: repository, history: graph.history)
        #expect(graph.history.said?.text == problem, "the same when nothing was left to change")
        try DNSSiteActions.block(["mail.example.org", "other.example.org"], in: repository, history: graph.history)
        #expect(graph.history.said?.text.hasSuffix(problem) == true)
        try DNSSiteActions.block(["other.example.org"], in: repository, history: graph.history)
        let plain = String(format: tr("Blocked %@ for every app. It is in Sites You Blocked."), "other.example.org")
        #expect(graph.history.said?.text == plain)
    }

    @Test("Allow and Block on log entries change only what they would, and nothing while editing is locked")
    func logEntriesChangeOnlyWhatTheyWould() throws {
        let graph = try graph()
        let repository = graph.store.repository
        let entries = [try FakeDNS.entry(1), try FakeDNS.entry(1), try FakeDNS.entry(2)]
        #expect(DNSSiteActions.changeable(entries, block: true, in: repository, locked: true) == [])
        #expect(DNSSiteActions.changeable(entries, block: true, in: repository, locked: false) == ["host1.example.com", "host2.example.com"])
        try DNSSiteActions.change(entries, block: true, in: repository, locked: false, history: graph.history)
        #expect(DNSSiteActions.changeable(entries, block: true, in: repository, locked: false) == [])
        #expect(repository.siteAccess(of: "host2.example.com") == .blocked)
    }

    @Test("a site a rule of one's own blocks is said to be blocked by that rule")
    func ownRuleIsToldApartFromAList() throws {
        let graph = try graph()
        try graph.store.repository.add(domainRule(.deny, "own.example.com", id: "own"), approved: true)
        #expect(graph.store.repository.siteAccess(of: "own.example.com", blockedBy: "own") == .ownRule)
    }

    @Test("the log holds still while the person is on it, counts what waits and shows it when asked")
    func logHoldsStillAndCountsWhatWaits() throws {
        let dns = DNSDashboardModel(clock: ManualClock())
        dns.handle(try FakeDNS.push(1, entries: [try FakeDNS.entry(1), try FakeDNS.entry(2)], previous: 0))
        #expect(dns.logRows.map(\.id) == [2, 1], "newest first")
        #expect(dns.logRows.count == 2 && dns.keptRows.timesWorkedOut == 1, "a redraw sorts nothing")
        dns.hold(true)
        dns.selection = [1]
        dns.handle(try FakeDNS.push(2, entries: [try FakeDNS.entry(3)], previous: 2))
        dns.hold(true)
        #expect(dns.logRows.map(\.id) == [2, 1])
        #expect(dns.waiting == 1)
        dns.showNew()
        #expect(dns.selection.isEmpty)
        #expect(dns.logRows.map(\.id) == [3, 2, 1])
        dns.hold(false)
        dns.sortOrder = [KeyPathComparator(\DNSLogRow.name)]
        #expect(dns.logRows.map(\.name) == ["host1.example.com", "host2.example.com", "host3.example.com"])
        #expect(dns.copyLines([2]).contains("host2.example.com A"))
    }

    @Test("only a pick that is listed holds the log, and an empty list of blocked names is never held")
    func hiddenPicksAndEmptyListsHoldNothing() throws {
        let dns = try graph().dns
        dns.holdTop(true)
        dns.handle(try FakeDNS.push(1, entries: [try FakeDNS.entry(1)], previous: 0))
        dns.selection = [1]
        #expect(dns.hasListedSelection)
        dns.filterText = "nothing like this"
        #expect(!dns.hasListedSelection)
        dns.filterText = ""
        dns.selection = [99]
        #expect(!dns.hasListedSelection)
        #expect(dns.shownTopBlocked.count == dns.topBlocked.count)
    }

    @Test("Command-C leaves the clipboard alone while a filter hides what was picked")
    func copyingHiddenPicksCopiesNothing() throws {
        let dns = DNSDashboardModel(clock: ManualClock())
        dns.handle(try FakeDNS.push(1, entries: [try FakeDNS.entry(1), try FakeDNS.entry(2)], previous: 0))
        #expect(dns.copied == nil)
        dns.selection = [1]
        #expect(dns.copied?.contains("host1.example.com A") == true)
        dns.filterText = "host2"
        #expect(dns.copied == nil)
    }

    @Test("a backup server comes back as typed after its tick was taken away")
    func backupServerComesBackAsTyped() {
        let settings = SettingsStore(AppSettings())
        settings.useBackupServer(true)
        settings.settings.dns.secondary?.preset = nil
        settings.settings.dns.secondary?.host = "dns.example.net"
        settings.useBackupServer(false)
        #expect(settings.settings.dns.secondary == nil)
        settings.useBackupServer(true)
        #expect(settings.settings.dns.secondary?.host == "dns.example.net")
    }

    @Test("what is wrong with an exception or a test domain is said while typing")
    func typingProblemsAreSaid() throws {
        var dns = AppSettings().dns
        #expect(dns.exceptionProblem(domain: "intranet.example.com", plainServer: "", profileID: nil) == nil)
        #expect(dns.exceptionProblem(domain: "not a name", plainServer: "", profileID: nil) != nil)
        try dns.addException(domain: "intranet.example.com")
        #expect(dns.exceptionProblem(domain: "intranet.example.com", plainServer: "", profileID: nil) != nil)
        #expect(DNSTestRunner.domainProblem("example.com") == nil)
        #expect(DNSTestRunner.domainProblem("192.0.2.1") != nil)
        #expect(DNSTestRunner.domainProblem("nothing") != nil)
    }

    @Test("the series of the DNS charts differ in more than their colour")
    func chartSeriesDifferInMoreThanColour() {
        #expect(Set(DNSSpeedSeries.allCases.map(\.mark)).count == 2)
        #expect(DNSSpeedSeries.average.opacity > DNSSpeedSeries.slowest.opacity)
        #expect(Set(DNSOutcomeSeries.allCases.map(\.symbol)).count == 2)
    }
}

/// The DNS log names the list that blocked a lookup.
@MainActor struct DNSLogListNameTests {
    @Test("a lookup blocked by the person's own list names it as every page does")
    func aBlockByTheOwnListNamesItAsThePagesDo() throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        try graph.store.repository.blockSite("ads.example.com")
        let list = try #require(graph.store.repository.blocklists.first)
        var entry = try FakeDNS.entry(1, outcome: "blocked")
        entry.groupID = list.id
        let text = try #require(DNSLogTable.blockedText(entry, in: graph.store.repository))
        #expect(text.contains(graph.store.repository.groupName(list.id)))
        #expect(!text.contains(RuleRepository.myBlocklistName))
        entry.groupID = "gone"
        #expect(DNSLogTable.blockedText(entry, in: graph.store.repository)?.contains("gone") == false)
    }
}

/// "% succeeded" on a DNS server's card.
struct DNSSuccessPercentTests {
    private func card(_ succeeded: Int, of completed: Int) -> DNSResolverCard {
        DNSResolverCard(
            kind: .primary, completed: completed, succeeded: succeeded, failed: completed - succeeded, failovers: 0, running: 0, aborted: 0)
    }

    @Test("a server with a failed lookup does not read 100 %, nor one with an answer 0 %")
    func theEndsMeanWhatTheySay() {
        #expect(card(999, of: 1000).successPercent == 99)
        #expect(card(1, of: 1000).successPercent == 1)
        #expect(card(1000, of: 1000).successPercent == 100)
        #expect(card(0, of: 5).successPercent == 0)
        #expect(card(3, of: 4).successPercent == 75)
        #expect(card(0, of: 0).successPercent == nil)
    }

    @Test("a lookup of today is listed with its time, and one of another day names the day")
    func anOlderLookupNamesItsDay() throws {
        let now = Date()
        let days = try (0...2).map { try #require(Calendar.current.date(byAdding: .day, value: -$0, to: now)) }
        #expect(DNSLogTable.timeText(now) == now.formatted(.dateTime.hour().minute().second()))
        #expect(Set(days.map { DNSLogTable.timeText($0) }).count == 3, "the same time on three days")
    }
}
