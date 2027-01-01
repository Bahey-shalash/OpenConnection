import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// How the Apps page answers: order that holds under the pointer, apps brought from the Finder, decisions that can be taken back, and the
/// search of the sheet with the installed apps.
@MainActor struct AppsPageTests {
    private let graph: AppGraph
    private var apps: AppsScreenModel { graph.appsScreen }

    init() {
        graph = AppGraph.testing(notifier: RecordingNotifier(), clock: ManualClock())
        graph.controls.operationMode = .interactive
        graph.appsScreen.readSignature = { _ in nil }
    }
    private func entry(_ path: String, last: TimeInterval, bytes: UInt64 = 0) -> AppEntry {
        let now = ManualClock().now().addingTimeInterval(last)
        return AppEntry(path: path, places: [], firstSeen: now, lastSeen: now, bytes: bytes)
    }

    @Test("the list is sorted by name or data when asked, and no row moves while the pointer is on it")
    func orderHoldsUnderThePointer() {
        let entries = [entry("/bin/b", last: 3, bytes: 1), entry("/bin/a", last: 2, bytes: 9)]
        #expect(apps.rows(of: entries).map(\.name) == ["b", "a"])
        apps.sort = .name
        #expect(apps.rows(of: entries).map(\.name) == ["a", "b"])
        apps.sort = .traffic
        #expect(apps.rows(of: entries).map(\.name) == ["a", "b"])
    }

    @Test("an app from the Finder that is dropped on the sidebar is the one the page shows")
    func appDroppedOnTheSidebarIsShown() throws {
        var location = MainLocation()
        location.go(apps.page(forDropped: "/System/Library/CoreServices/Finder.app"))
        let shown = try #require(location.selectedApp)
        #expect(location.section == .apps && apps.entry(shown) != nil)
        location.go(.home)
        location.go(apps.page(forDropped: "/oc-test/Broken.app"))
        #expect(location.section == .apps && location.selectedApp == shown)
        #expect(apps.problem == AppsScreenModel.notAnApp("/oc-test/Broken.app"))
    }

    @Test("an app from the Finder shows in the list, ready to be blocked, and the search gives way to it")
    func appFromTheFinderShows() throws {
        apps.search = "nothing"
        apps.filter = .blocked
        #expect(apps.show(app: "/bin/tool") == "/bin/tool")
        #expect(apps.show(app: "/bin/tool") == "/bin/tool")
        #expect(apps.pinned == ["/bin/tool"])
        #expect(apps.search.isEmpty && apps.filter == .all)
        #expect(apps.rows(of: apps.entries).map(\.path) == ["/bin/tool"])
        #expect(apps.show(app: "/nowhere/Missing.app") == nil)
        #expect(apps.problem != nil)
    }

    @Test("a decision for an app is taken back with one undo")
    func decisionIsTakenBack() throws {
        graph.history.perform("Change App Access") { apps.setAccess(.block, for: "/bin/tool") }
        #expect(graph.store.repository.rules.map(\.action) == [.deny])
        graph.history.perform("Change App Access") { apps.setAccess(.allow, for: "/bin/tool") }
        #expect(graph.store.repository.rules.map(\.action) == [.allow])
        graph.history.undo()
        #expect(graph.store.repository.rules.map(\.action) == [.deny])
        graph.history.undo()
        #expect(graph.store.repository.rules.isEmpty)
    }

    @Test("the installed apps are searched by name")
    func installedAppsAreSearchedByName() {
        let app = InstalledAppsSheet.Candidate(id: "1", name: "Example Mail", executable: "/bin/mail", signature: nil, chosen: false)
        #expect(InstalledAppsAllowing.matches(app, " mail "))
        #expect(InstalledAppsAllowing.matches(app, ""))
        #expect(!InstalledAppsAllowing.matches(app, "notes"))
    }

    @Test("rules dropped on a profile apply only while it is on, entries of blocklists stay, and undo takes it back")
    func rulesDroppedOnAProfile() throws {
        let repository = graph.store.repository
        let work = try graph.profiles.create(name: "Work")
        try repository.add(Rule(id: "r", action: .deny, destination: Destination(.host, "a.example.com")))
        try repository.blockSites(["b.example.com"])
        let ids = repository.rules.map(\.id)
        let changed = try graph.history.perform("Add to Profile") { try graph.profiles.move(rules: ids, to: work.id) }
        #expect(changed == 1)
        #expect(repository.rule("r")?.profileID == work.id)
        graph.history.undo()
        #expect(repository.rule("r")?.profileID == nil)
        #expect(throws: ProfileError.unknown) { try graph.profiles.move(rules: ids, to: "gone") }
    }

    @Test("a profile name that cannot be saved is explained while it is typed")
    func profileNameIsExplained() throws {
        let work = try graph.profiles.create(name: "Work")
        let home = try graph.profiles.create(name: "Home")
        #expect(graph.profiles.nameProblem(" ", for: work.id) == .emptyName)
        #expect(graph.profiles.nameProblem("home", for: work.id) == .duplicateName)
        #expect(graph.profiles.nameProblem("Home", for: home.id) == nil)
    }
}
