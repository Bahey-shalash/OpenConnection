import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import SwiftUI
import Testing
@testable import OpenConnectionKit

/// Policy files in the app against a service that is played: what an export holds, and which file a review is of.
@MainActor struct PolicyFileModelTests {
    private func attached(_ backend: FakeBackend) async -> RuleStore {
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        return store
    }

    @Test("an exported policy file leaves out a public suffix and says so", .publicSuffixList)
    func anExportedPolicyFileLeavesOutAPublicSuffix() async throws {
        var shop = domainRule(.deny, "co.uk", id: "suffix")
        var ads = domainRule(.deny, "ads.example", id: "name")
        (shop.groupID, ads.groupID) = ("ads", "ads")
        let backend = FakeBackend(rules: [shop, ads], groups: [RuleGroup(id: "ads", enabled: true, isBlocklist: true, name: "Ads")])
        let store = await attached(backend)
        let model = PolicyFileModel(mirror: store.mirror, feed: MonitorFeed(clock: ManualClock()))
        let scratch = ScratchFolder("policy-export")
        let folder = try scratch.directory()
        let losses = await model.export(["ads"], to: folder)
        #expect(try String(contentsOf: folder.appendingPathComponent("ads.txt"), encoding: .utf8) == "ads.example\n")
        #expect(losses?.count == 1)
    }

    @Test("the sheet grows with a long problem, so that its buttons stay in sight")
    func theSheetHoldsALongProblem() async throws {
        let scratch = ScratchFolder("policy-problem")
        let file = try scratch.directory().appendingPathComponent("policy.json")
        try Data(#"{"schema": 1, "mode": "enforce", "lists": [{"id": "ads", "path": "ads.txt"}]}"#.utf8).write(to: file)
        let graph = AppGraph.testing()
        let backend = FakeBackend()
        await backend.setPush(false)
        await graph.store.attach(backend)
        func height(_ view: some View) -> CGFloat { NSHostingView(rootView: view.appParts(graph)).fittingSize.height }
        let empty = height(PolicyFileSheet())
        await graph.policyFile.open(file)
        let problem = try #require(graph.policyFile.problem)
        #expect(height(PolicyFileSheet()) >= empty + height(ProblemText(problem).frame(width: 500)) - 60, "60 points are free without a problem")
        #expect(height(PolicyFileSheet()) > 170)
    }

    @Test("a policy file opened after the one before was cancelled is the one shown")
    func aCancelledPolicyFileIsNotShown() async throws {
        let scratch = ScratchFolder("policy-cancel")
        func file(blocking name: String) throws -> URL {
            let folder = try scratch.directory()
            let list = PolicyFile.List(id: "ads", path: "ads.txt", format: .domains)
            try PolicyFile(mode: .enforce, profiles: [:], lists: [list], exceptions: []).serialized().write(to: folder.appendingPathComponent("policy.json"))
            try Data((name + "\n").utf8).write(to: folder.appendingPathComponent("ads.txt"))
            return folder.appendingPathComponent("policy.json")
        }
        let store = await attached(FakeBackend())
        let feed = MonitorFeed(clock: ManualClock())
        let traffic = FakeTraffic()
        feed.trafficSource = traffic
        let (asked, gate) = (Occurrence(), AsyncStream<Void>.makeStream())
        traffic.beforeDestinationsAnswer = {
            asked.fulfill()
            for await _ in gate.stream { break }
        }
        let model = PolicyFileModel(mirror: store.mirror, feed: feed)
        let (first, second) = (try file(blocking: "first.example"), try file(blocking: "second.example"))
        let opening = Task { await model.open(first) }
        await asked.wait(timeout: .seconds(60))
        // Cancel closes the sheet. A file dropped on the settings opens it again, which resets the model and opens that file.
        model.reset()
        let next = Task { await model.open(second) }
        for _ in 0..<50 { await Task.yield() }
        gate.continuation.finish()
        await opening.value
        await next.value
        #expect(model.review?.url == second)
        #expect(model.review?.plan.newlyBlocked == ["second.example"])
        #expect(!model.busy)
    }

    @Test("going back from a policy file brings a list back under the name the person gave it, also after the next start")
    func goingBackKeepsTheNameOfAList() async throws {
        let scratch = ScratchFolder("policy-names")
        func file(_ lists: [String]) throws -> URL {
            let folder = try scratch.directory()
            let all = lists.map { PolicyFile.List(id: $0, path: $0 + ".txt", format: .domains) }
            try PolicyFile(mode: .enforce, profiles: [:], lists: all, exceptions: []).serialized().write(to: folder.appendingPathComponent("policy.json"))
            for name in lists { try Data("\(name).example\n".utf8).write(to: folder.appendingPathComponent(name + ".txt")) }
            return folder.appendingPathComponent("policy.json")
        }
        let backend = FakeBackend()
        let store = await attached(backend)
        let model = PolicyFileModel(mirror: store.mirror, feed: MonitorFeed(clock: ManualClock()))
        func approve() async {
            model.agreesToUnblock = true
            await model.approve()
            #expect(model.page == .finished && model.problem == nil)
            await store.mirror.settingsSync.pushNow()
        }
        await model.open(try file(["ads", "more"]))
        await approve()
        let more = try #require(store.blocklists.first { $0.id.hasSuffix("more") }?.id)
        try store.repository.renameGroup(more, name: "Trackers", details: "")
        await store.flushRemote()
        await model.open(try file(["ads"]))
        await approve()
        #expect(store.blocklists.count == 1)
        await model.goBack()
        await approve()
        #expect(store.groupName(more) == "Trackers")
        let next = makeStore()
        await next.attach(backend)
        #expect(next.groupName(more) == "Trackers")
    }

    @Test("a review says when the history is longer than what was looked at", arguments: [(5_000, true), (5_001, false)])
    func aLongHistoryIsNotReadAsWhole(rows: Int, whole: Bool) async throws {
        let scratch = ScratchFolder("policy-history")
        let folder = try scratch.directory()
        let list = PolicyFile.List(id: "ads", path: "ads.txt", format: .domains)
        try PolicyFile(mode: .enforce, profiles: [:], lists: [list], exceptions: []).serialized().write(to: folder.appendingPathComponent("policy.json"))
        try Data("ads.example\n".utf8).write(to: folder.appendingPathComponent("ads.txt"))
        let feed = MonitorFeed(clock: ManualClock())
        let traffic = FakeTraffic()
        traffic.destinationRows = (0..<rows).map {
            TrafficDestinationRow(
                process: "/bin/app", host: "h\($0).example", firstSeen: 0, lastSeen: Int64($0), connections: 1, allowed: 1, denied: 0, bytesIn: 0,
                bytesOut: 0)
        }
        feed.trafficSource = traffic
        let model = PolicyFileModel(mirror: await attached(FakeBackend()).mirror, feed: feed)
        await model.open(folder.appendingPathComponent("policy.json"))
        #expect(model.review?.readWholeHistory == whole)
    }
}
