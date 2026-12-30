import Clocks
import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// Policy files in the app, with real files and the real service: nothing changes before the approval, and the way back works.
extension RealServiceIntegrationTests {
    private func manifest(mode: String = "enforce", lists: [String]) -> Data {
        let file = PolicyFile(
            mode: PolicyFile.Mode(rawValue: mode) ?? .enforce, profiles: [:], lists: lists.map { .init(id: $0, path: $0 + ".txt", format: .domains) },
            exceptions: [])
        return file.serialized()
    }
    private func folder(_ files: [String: Data]) throws -> URL {
        let folder = try scratch.directory()
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        return folder
    }
    private func names(_ store: RuleStore) -> [String] {
        store.repository.policy.rules.compactMap { $0.groupID == nil ? nil : $0.destination?.value }.sorted()
    }

    @Test("a policy file is looked at, approved and taken back")
    func policyFileIsLookedAtApprovedAndTakenBack() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        let model = PolicyFileModel(mirror: store.mirror, feed: MonitorFeed(clock: SystemClock()))
        let folder = try folder(["policy.json": manifest(lists: ["ads"]), "ads.txt": Data("ads.example\nold.example\n".utf8)])
        let file = folder.appendingPathComponent("policy.json")

        await model.open(file)
        #expect(model.problem == nil && model.page == .review && model.mayApprove)
        #expect(model.review?.plan.newlyBlocked == ["ads.example", "old.example"])
        #expect(names(store).isEmpty, "looking changes nothing")
        await model.approve()
        #expect(model.problem == nil && model.page == .finished)
        #expect(names(store) == ["ads.example", "old.example"])

        // A name less lets something through, which needs its own yes.
        try Data("ads.example\n".utf8).write(to: folder.appendingPathComponent("ads.txt"))
        await model.open(file)
        #expect(model.review?.plan.newlyUnblocked == ["old.example"] && !model.mayApprove)
        await model.approve()
        #expect(names(store).count == 2, "nothing happens without the agreement")
        model.agreesToUnblock = true
        await model.approve()
        #expect(names(store) == ["ads.example"])

        await model.goBack()
        #expect(model.page == .review && model.review?.plan.newlyBlocked == ["old.example"])
        await model.approve()
        #expect(names(store) == ["ads.example", "old.example"])
    }

    @Test("a file that changed after it was looked at is shown again instead of applied")
    func aFileThatChangedIsShownAgain() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        let model = PolicyFileModel(mirror: store.mirror, feed: MonitorFeed(clock: SystemClock()))
        let folder = try folder(["policy.json": manifest(lists: ["ads"]), "ads.txt": Data("ads.example\n".utf8)])
        await model.open(folder.appendingPathComponent("policy.json"))
        try Data("other.example\n".utf8).write(to: folder.appendingPathComponent("ads.txt"))
        await model.approve()
        #expect(model.page == .review && model.review?.plan.newlyBlocked == ["other.example"])
        #expect(model.problem == "A file or the lists in use changed since you looked. This is the change as it is now.")
        #expect(names(store).isEmpty)
    }

    @Test("a preview, a broken file and a missing list cannot be approved")
    func whatCannotBeApproved() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        let model = PolicyFileModel(mirror: store.mirror, feed: MonitorFeed(clock: SystemClock()))
        let folder = try folder([
            "preview.json": manifest(mode: "preview", lists: ["ads"]), "ads.txt": Data("ads.example\n".utf8), "broken.json": Data("{".utf8),
            "missing.json": manifest(lists: ["gone"])
        ])
        await model.open(folder.appendingPathComponent("preview.json"))
        #expect(model.page == .review && !model.mayApprove)
        for name in ["broken.json", "missing.json"] {
            model.reset()
            await model.open(folder.appendingPathComponent(name))
            #expect(model.page == .chooseFile && model.problem != nil, "\(name)")
        }
    }

    @Test("the lists in use are written as files that say the same, and no file is replaced")
    func listsAreWrittenAsFiles() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        try store.repository.importBlocklist(Data("ads.example\n".utf8), name: "Ads")
        await store.flushRemote()
        let model = PolicyFileModel(mirror: store.mirror, feed: MonitorFeed(clock: SystemClock()))
        let folder = try folder([:])
        let lists = Set(store.repository.blocklists.map(\.id))
        #expect(await model.export(lists, to: folder) == [])
        #expect(try String(contentsOf: folder.appendingPathComponent("ads.txt"), encoding: .utf8) == "ads.example\n")
        #expect(await model.export(lists, to: folder) == nil)
        #expect(model.problem == "There is a file “ads.txt” already. Choose another folder.")
    }

    @Test("without the service nothing is compared")
    func withoutTheServiceNothingIsCompared() async throws {
        let store = makeStore(SystemClock())
        let model = PolicyFileModel(mirror: store.mirror, feed: MonitorFeed(clock: SystemClock()))
        await model.open(URL(fileURLWithPath: "/nowhere/policy.json"))
        #expect(model.problem == "Connect the background service first." && model.page == .chooseFile)
    }

    @Test("with the service a deleted temporary rule comes back although dates travel in whole seconds, and leaves again")
    func undoWithTheService() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        let history = ChangeHistory(repository: store.repository, clock: SystemClock())
        var rule = Rule(id: "soon", action: .deny, destination: Destination(.host, "soon.example"))
        rule.lifetime = Lifetime(.untilDate, deadline: Date().addingTimeInterval(3_600.4))
        try history.perform("Add Rule") { try store.repository.add(rule) }
        await store.flushRemote()
        await store.mirror.reloadConfiguration()
        history.undo()
        #expect(store.repository.rule("soon") == nil)
        #expect(history.redoName == "Add Rule")
        await store.flushRemote()
        await store.mirror.reloadConfiguration()
        #expect(store.repository.rule("soon") == nil)
        history.redo()
        await store.flushRemote()
        await store.mirror.reloadConfiguration()
        #expect(store.repository.rule("soon") != nil)
        store.detach()
        #expect(history.undoName == nil, "the steps belong to the service's rules")
    }
}
