import Foundation
import PolicyCore
import PortsTestSupport
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The Blocking page: what may be typed or dropped, moving a site from one card to the other, and lists from files.
@MainActor @Suite(.publicSuffixList) struct BlockingActionsTests {
    private let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: ManualClock())
    private var repository: RuleRepository { graph.store.repository }
    private var history: ChangeHistory { graph.history }
    private var blocked: [String] { repository.myBlockedRules.compactMap { $0.destination?.value } }

    @Test("several pasted sites are told apart at lines, commas and spaces")
    func severalPastedSitesAreToldApart() {
        let (hosts, others) = SiteEntry.several(in: "https://a.example.com/x, b.example.com\nhello;a.example.com 198.51.100.7")
        #expect(hosts == ["a.example.com", "b.example.com", "198.51.100.7"])
        #expect(others == ["hello"])
    }

    @Test("the field says what is wrong while the person types, and nothing when the site can be blocked")
    func fieldSaysWhatIsWrong() throws {
        #expect(SiteEntry.problem(in: "", covering: repository.blockedSite) == nil)
        #expect(SiteEntry.problem(in: "example", covering: repository.blockedSite) != nil)
        #expect(SiteEntry.problem(in: "ads.example.com", covering: repository.blockedSite) == nil)
        try repository.blockSites(["example.com"])
        #expect(repository.blockedSite(covering: "ads.example.com") == "example.com")
        #expect(SiteEntry.problem(in: "ads.example.com", covering: repository.blockedSite) != nil)
        #expect(SiteEntry.problem(in: "ads.example.com other.example", covering: repository.blockedSite) == nil)
        #expect(repository.blockedSite(covering: "badexample.com") == nil)
    }

    /// Whether a page blocks the whole site, or only the one name that was shown, must not depend on where "Block for Every App" was picked.
    @Test("a www address is blocked as its whole site, wherever it is picked or dropped, and every place answers", arguments: 0..<4)
    func wwwIsBlockedAsTheWholeSite(place: Int) throws {
        let record = DestinationRecord(
            key: DestinationRecord.key(process: "/bin/app", destination: "www.example.com"), processPath: "/bin/app", destination: "www.example.com",
            firstSeen: graph.store.now, lastSeen: graph.store.now)
        func block() throws {
            switch place {
            case 0: graph.monitorActions.blockForEveryApp(["www.example.com"])
            case 1: graph.appsScreen.blockForEveryApp(record, history: history)
            case 2: _ = graph.destinationsScreen.blockForEveryApp([record])
            default: try DNSSiteActions.block(["www.example.com"], in: repository, history: history)
            }
        }
        try block()
        #expect(blocked == ["example.com"])
        #expect(history.said?.text.contains("example.com") == true)
        history.hush()
        try block()
        #expect(history.said?.text.contains("example.com") == true, "it was blocked already, and the click is answered all the same")
        #expect(blocked == ["example.com"])
    }

    /// The changes of the page's cards, as a card on screen has them.
    private func changes(on page: BlockingPageState) throws -> BlockingChanges {
        final class Box { var changes: BlockingChanges? }
        struct Card: View {
            let changes: BlockingChanges
            let box: Box
            var body: some View {
                box.changes = changes
                return Color.clear.frame(width: 10, height: 10)
            }
        }
        let box = Box()
        let host = NSHostingView(rootView: Card(changes: BlockingChanges(page: page), box: box).appParts(graph))
        host.frame = NSRect(x: 0, y: 0, width: 10, height: 10)
        host.layoutSubtreeIfNeeded()
        return try #require(box.changes)
    }

    @Test("a site that is allowed for another profile can be blocked for every app, though a domain above it is blocked")
    func allowedSiteUnderABlockedDomainIsBlocked() throws {
        try repository.blockSites(["example.com"])
        try repository.addProfile(Profile(id: "travel", name: "Travel"))
        try repository.allowSite("shop.example.com", profiles: ["travel"])
        let page = BlockingPageState()
        let changes = try changes(on: page)
        changes.block(["shop.example.com"])
        #expect(repository.allowedSites.isEmpty)
        #expect(history.said != nil)
        #expect(!page.lit.isEmpty)
        history.undo()
        #expect(repository.allowedSites.map(\.name) == ["shop.example.com"])
    }

    @Test("dropping a site that is blocked already shows where it stands, and changes nothing")
    func blockedSiteIsShown() throws {
        try repository.blockSites(["example.com"])
        let page = BlockingPageState()
        try changes(on: page).block(["ads.example.com"])
        #expect(page.lit == ["blocked:example.com"])
        #expect(blocked == ["example.com"])
    }

    @Test("only the sites that were really allowed are counted")
    func onlyAllowedSitesAreCounted() throws {
        try repository.blockSites(["one.example", "two.example"])
        try repository.allowSite("there.example")
        let page = BlockingPageState()
        try changes(on: page).allowInstead(["one.example", "there.example", "198.51.100.7"])
        #expect(history.said?.text == tr("%@ allowed", "one.example"))
        #expect(page.problem?.contains("198.51.100.7") == true)
    }

    @Test("an app that cannot be blocked is named, also beside one that is")
    func appThatCannotBeBlockedIsNamed() {
        let broken = "/oc-test/Broken.app"
        graph.monitorActions.block([.app(broken), .app("/bin/ls")])
        #expect(repository.rules.count == 1)
        #expect(history.said?.text.contains("Broken") == true)
        #expect(history.said?.offersUndo == true)
        graph.monitorActions.block([.app(broken)])
        #expect(history.said?.text == AppsScreenModel.notAnApp(broken))
    }

    @Test("an app that lies in Applications as a link is blocked and shown as the program that runs")
    func linkedAppIsBlockedAsTheProgramThatRuns() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let real = folder.appendingPathComponent("elsewhere/Browser.app")
        try files.createDirectory(at: real.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Browser"], format: .xml, options: 0)
        try info.write(to: real.appendingPathComponent("Contents/Info.plist"))
        let program = real.appendingPathComponent("Contents/MacOS/Browser").path
        #expect(files.createFile(atPath: program, contents: Data(), attributes: [.posixPermissions: 0o755]))
        let link = folder.appendingPathComponent("Browser.app")
        try files.createSymbolicLink(at: link, withDestinationURL: real)
        let resolved = try #require(realpath(program, nil))
        defer { free(resolved) }
        let running = String(cString: resolved)
        graph.monitorActions.block([.app(link.path)])
        #expect(try decision("example.com", by: running) == .deny)
        #expect(try decision("example.com", by: "/bin/app") != .deny)
        #expect(graph.appsScreen.show(app: link.path) == running)
    }

    /// What the list matcher of the filter answers for a connection to `host`.
    private func decision(_ host: String, by program: String = "/bin/app") throws -> Action {
        var engine = try PolicyEngine(policy: repository.configuration.policy(forProfile: repository.activeProfileID))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: program), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, verifiedHostnames: [host], timestamp: repository.now)
        return engine.evaluate(flow).action
    }

    @Test("a www address that was allowed does not get through once it is blocked, wherever that is done", arguments: 0..<7)
    func blockedWWWAddressLosesItsException(place: Int) throws {
        let picked = "www.example.com"
        try repository.blockSites(["other.example"])
        try DNSSiteActions.allow([picked, "shop.example.com"], in: repository, history: history)
        #expect(repository.myBlockedRules.count == 1 && repository.allowedSites.count == 2)
        let record = DestinationRecord(
            key: DestinationRecord.key(process: "/bin/app", destination: picked), processPath: "/bin/app", destination: picked,
            firstSeen: graph.store.now, lastSeen: graph.store.now)
        switch place {
        case 0: graph.monitorActions.blockForEveryApp([picked])
        case 1: graph.appsScreen.blockForEveryApp(record, history: history)
        case 2: _ = graph.destinationsScreen.blockForEveryApp([record])
        case 3: try DNSSiteActions.block([picked], in: repository, history: history)
        case 4:
            SiteActions(repository: repository, verdicts: graph.verdicts, history: history).blockEveryApp([SiteTarget(host: picked, app: "/bin/app")])
        case 5: try changes(on: BlockingPageState()).block([SiteEntry.toBlock(picked)])
        default:
            graph.simulation.use(site: picked)
            try graph.simulation.keep(.deny, forEveryApp: true)
        }
        #expect(try decision(picked) == .deny)
        #expect(try decision("example.com") == .deny)
        #expect(try decision("shop.example.com") != .deny, "that exception was not about the picked site")
        #expect(repository.allowedSites.contains { $0.name == "shop.example.com" })
        if place < 6 { #expect(history.said?.text.contains("shop.example.com") == true, "the answer names what still gets through") }
    }

    @Test("an allowed www address is still to block although its domain is blocked, and one of a public suffix is a site of its own")
    func allowedWWWAddressIsLeftToBlock() throws {
        try repository.blockSites(["example.com", "gov.uk"])
        try repository.allowSite("www.example.com")
        try repository.allowSite("www.gov.uk")
        #expect(repository.leftToBlock(["example.com", "gov.uk"]) == ["example.com"])
        try changes(on: BlockingPageState()).block(["example.com"])
        #expect(try decision("www.example.com") == .deny)
        try repository.blockSite("gov.uk")
        #expect(try decision("www.gov.uk") != .deny)
    }

    @Test("a site that is allowed for another profile can be typed and blocked though a domain above it is blocked")
    func siteAllowedElsewhereCanBeTyped() throws {
        try repository.blockSites(["example.com"])
        try repository.addProfile(Profile(id: "travel", name: "Travel"))
        try repository.allowSite("shop.example.com", profiles: ["travel"])
        #expect(repository.settledSite(covering: "shop.example.com") == nil)
        #expect(SiteEntry.problem(in: "shop.example.com", covering: repository.settledSite) == nil)
        #expect(SiteEntry.problem(in: "ads.example.com", covering: repository.settledSite) != nil)
    }

    @Test("the shipped lists come first, the others by name, and a removed list returns to its place")
    func listsKeepTheirPlace() throws {
        for name in ["Trackers", "ads"] { _ = try repository.addGroup(name: name, isBlocklist: true) }
        for item in ["google", "analytics"] {
            let id = try repository.addGroup(name: item, isBlocklist: true).id
            repository.updateGroupMetadata(id) { $0.builtInID = item }
        }
        func names() -> [String] { repository.shownBlocklists.map { repository.groupName($0.id) } }
        #expect(names() == ["analytics", "google", "ads", "Trackers"])
        let first = try #require(repository.shownBlocklists.first)
        try history.perform("Remove List") { try repository.deleteGroup(first.id, deleteRules: true) }
        #expect(names() == ["google", "ads", "Trackers"])
        history.undo()
        #expect(names() == ["analytics", "google", "ads", "Trackers"])
    }

    @Test("a removed profile and a removed rule group return to their place")
    func profilesAndGroupsKeepTheirPlace() throws {
        for name in ["Travel", "Home", "work"] {
            _ = try repository.addGroup(name: name)
            _ = try graph.profiles.create(name: name, mode: .silentAllow, networks: [])
        }
        func names() -> [String] { repository.shownProfiles.map(\.name) }
        func groups() -> [String] { repository.shownRuleGroups.map { repository.groupName($0.id) } }
        #expect(names() == ["Home", "Travel", "work"])
        #expect(groups() == ["Home", "Travel", "work"])
        let group = try #require(repository.shownRuleGroups.first)
        let profile = try #require(repository.shownProfiles.first)
        try history.perform("Delete Group") { try repository.deleteGroup(group.id, deleteRules: true) }
        try history.perform("Delete Profile") { try repository.deleteProfile(profile.id, deleteRules: true) }
        #expect(names() == ["Travel", "work"])
        history.undo()
        history.undo()
        #expect(names() == ["Home", "Travel", "work"])
        #expect(groups() == ["Home", "Travel", "work"])
    }

    @Test("several sites are blocked in one step, each once")
    func severalSitesAreBlockedInOneStep() throws {
        try history.perform("Block Site") { _ = try repository.blockSites(["a.example.com", "b.example.com", "a.example.com"]) }
        #expect(blocked == ["a.example.com", "b.example.com"])
        #expect(try repository.blockSites(["a.example.com"]).isEmpty)
        history.undo()
        #expect(blocked.isEmpty)
    }

    @Test("a site moved from one card to the other leaves the first, and one undo takes the move back")
    func siteMovedBetweenCardsIsOneStep() throws {
        try repository.blockSites(["a.example.com", "198.51.100.7"])
        try history.perform("Allow Site") { _ = try repository.allowInstead(["a.example.com", "198.51.100.7"]) }
        #expect(blocked == ["198.51.100.7"])
        #expect(repository.allowedSites.map(\.name) == ["a.example.com"])
        #expect(repository.allowedSites.first?.includesSubdomains == true)
        history.undo()
        #expect(blocked == ["198.51.100.7", "a.example.com"])
        #expect(repository.allowedSites.isEmpty)
        try repository.allowInstead(["a.example.com"])
        try history.perform("Block Site") { _ = try repository.blockInstead(["a.example.com"]) }
        #expect(repository.allowedSites.isEmpty)
        #expect(blocked.contains("a.example.com"))
        history.undo()
        #expect(repository.allowedSites.map(\.name) == ["a.example.com"])
        #expect(!blocked.contains("a.example.com"))
    }

    @Test("blocking a site whose entry was switched off switches it on again")
    func blockingASwitchedOffEntryBlocksIt() throws {
        try repository.blockSites(["a.example.com", "b.example.com"])
        try repository.setEnabled(false, ruleIDs: repository.myBlockedRules.map(\.id))
        #expect(repository.siteAccess(of: "a.example.com") == .open)
        let added = try history.perform("Block Site") { try repository.blockSites(["a.example.com"]) }
        #expect(added == ["a.example.com"])
        #expect(repository.blockedSite(covering: "a.example.com") == "a.example.com")
        try repository.blockSite("b.example.com")
        #expect(repository.blockedSite(covering: "b.example.com") == "b.example.com")
        #expect(blocked.count == 2)
        #expect(repository.siteAccess(of: "b.example.com") == .blocked)
    }

    @Test("a site that is switched off is not shown as blocked, alone, with its list or in a profile")
    func switchedOffSitesAreNotShownAsBlocked() throws {
        try repository.blockSites(["a.example.com", "b.example.com"])
        let list = try #require(repository.ownBlocklist?.id)
        func reasons() -> [String?] { repository.myBlockedRules.map { SiteRows.whyNotBlocked($0, in: repository) } }
        let off = tr("Switched off, so it is not blocked")
        #expect(reasons() == [nil, nil])
        try repository.setEnabled(false, ruleIDs: [repository.myBlockedRules[0].id])
        #expect(reasons() == [off, nil])
        try repository.setGroupEnabled(false, groupID: list)
        #expect(reasons() == [off, off])
        try repository.blockSites(["a.example.com"])
        #expect(reasons() == [nil, nil], "blocking one again switches the list on")
        let travel = try graph.profiles.create(name: "Travel", mode: .silentAllow, networks: [])
        try repository.setGroup(list, disabled: true, inProfile: travel.id)
        #expect(reasons() == [nil, nil], "the profile is not on")
        repository.activeProfileID = travel.id
        let paused = tr("Not blocked while the profile “%@” is on", "Travel")
        #expect(reasons() == [paused, paused])
    }

    @Test("a file becomes a list named after it, and a second one of the same name gets a number")
    func fileBecomesAListNamedAfterIt() throws {
        let first = try repository.importList(Data("ads.example.com\n".utf8), fileName: "Ads.txt")
        let second = try repository.importList(Data("other.example.com\n".utf8), fileName: "Ads.txt")
        #expect(repository.groupName(first.groupID) == "Ads")
        #expect(repository.groupName(second.groupID) == "Ads 2")
        #expect(throws: (any Error).self) { try repository.importList(Data("\n".utf8), fileName: "Empty.txt") }
        #expect(repository.blocklists.count == 2)
    }

    @Test("before a file goes into a list the numbers are known, and adding keeps what the list has")
    func addingToAListKeepsItsEntries() throws {
        let id = try repository.importList(Data("a.example.com\nb.example.com\n".utf8), fileName: "Ads").groupID
        let file = Data("b.example.com\nc.example.com\n".utf8)
        #expect(try repository.listImportPlan(file, into: id) == ListImportPlan(now: 2, inFile: 2, new: 1, missing: 1))
        try history.perform("Import List File") { _ = try repository.addEntries(file, to: id) }
        #expect(repository.rules(inGroup: id).count == 3)
        history.undo()
        #expect(repository.rules(inGroup: id).count == 2)
    }

    @Test("text with one site in each line is carried as several, and one drop of them is undone in one step")
    func severalDroppedSitesAreOneStep() throws {
        let carried = try #require(Carried("https://a.example.com/x\nb.example.com\n"))
        #expect(carried.sites == ["a.example.com", "b.example.com"])
        #expect(Carried("a.example.com\na.example.com")?.site == "a.example.com")
        #expect(Carried("a.example.com\nand more") == nil)
        try history.perform("Block Site") { _ = try repository.blockInstead(carried.sites) }
        #expect(blocked == ["a.example.com", "b.example.com"])
        history.undo()
        #expect(blocked.isEmpty)
    }

    @Test("a site allowed for an hour is not made a permanent exception by allowing it again")
    func allowingAgainKeepsTheExceptionAsItIs() throws {
        try repository.blockSites(["other.example"])
        try repository.allowSite("a.example.com", until: repository.now.addingTimeInterval(3_600))
        let before = repository.allowedSites
        #expect(try repository.allowInstead(["a.example.com"]).allowed.isEmpty)
        #expect(repository.allowedSites == before)
    }

    @Test("replacing a very long list says beforehand that it cannot be undone")
    func replacingAVeryLongListWarns() {
        let long = ChangeHistory.largest
        #expect(ListImportPlan(now: 10, inFile: 10, new: 5, missing: 5).undoWarning == nil)
        #expect(ListImportPlan(now: long + 1, inFile: 1, new: 0, missing: long + 1).undoWarning == tr("Replacing cannot be undone."))
        #expect(ListImportPlan(now: 1, inFile: long + 1, new: long + 1, missing: 1).undoWarning == tr("Neither choice can be undone."))
    }

    @Test("a file goes where it was meant to, although the chooser closes before it hands the file over")
    func chosenFileKeepsItsPurpose() {
        var errand = FileErrand<String>()
        errand.changed(to: "ads")
        errand.changed(to: nil)
        #expect(errand.finish() == "ads")
        #expect(errand.finish() == nil, "one file for each wish")
    }

    @Test("a list that came without a name can be given one, and taken back")
    func listWithoutANameCanBeNamed() throws {
        let id = try repository.addGroup(name: "Ads", isBlocklist: true).id
        repository.groupMetadata.removeValue(forKey: id)
        #expect(repository.groupName(id) == tr("Unnamed List"))
        try history.perform("Rename List") { try repository.renameGroup(id, name: "Trackers", details: "") }
        #expect(repository.groupName(id) == "Trackers")
        history.undo()
        #expect(repository.groupName(id) == tr("Unnamed List"))
    }

    @Test("a site can be blocked although a list from a file is called like my own list, which exists once")
    func aForeignListMayHaveTheNameOfMine() throws {
        let foreign = try repository.importBlocklist(Data("ads.example\n".utf8), name: "My Blocklist").group.id
        let entry = try repository.blockSite("x.example")
        #expect(entry.groupID != foreign)
        #expect(try repository.blockSite("y.example").groupID == entry.groupID)
        #expect(repository.rules(inGroup: foreign).count == 1, "the list from the file stays as it was")
        #expect(throws: (any Error).self) { try repository.addGroup(name: "My Blocklist", isBlocklist: true) }
        #expect(throws: (any Error).self) { try repository.addGroup(name: "my blocklist") }
    }
}
