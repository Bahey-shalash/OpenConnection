import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// The app notes beside the rules which of them still wait for a look (`rules.<id>.approved` in the settings object); a `.lsbackup`
/// states it in the rule itself.
extension ModelCommandsTests {
    private var noted: String {
        #"{"schema":1,"settings":{},"groups":{},"rules":{"r1":{"created":"2026-01-01T00:00:00Z","modified":"2026-01-01T00:00:00Z","approved":false}}}"#
    }
    private func approvals(_ service: FakeService) throws -> [String: Bool] {
        guard case .object(let rules)? = try JSONValue.parse(service.settingsData).lookup("rules") else { return [:] }
        return rules.compactMapValues {
            guard case .bool(let approved)? = $0.lookup("approved") else { return nil }
            return approved
        }
    }

    @Test("a rule that waits for a look is still waiting after a backup made and restored here")
    func approvalGoesThroughABackup() async throws {
        let source = FakeService(configuration: sampleConfiguration())
        source.settingsData = Data(noted.utf8)
        let files = MemoryFiles()
        _ = await invoke(["export-model", "--format", "lsbackup", "/tmp/b"], service: source, files: files)
        let document = try LSBackup.decode(try #require(files["/tmp/b"])).document
        #expect(document.rules.filter { !$0.approved }.count == 1)

        for more in [[], ["--no-settings"]] {
            let target = FakeService()
            target.settingsData = Data(#"{"schema":1,"settings":{},"groups":{},"rules":{}}"#.utf8)
            let run = await invoke(["restore-model", "/tmp/b"] + more, service: target, files: files)
            #expect(run.status == 0, "\(run.err)")
            let waiting = target.configuration.policy.rules.filter { $0.isApproved == false }.map(\.id)
            #expect(waiting.count == 1)
            #expect(try approvals(target) == [try #require(waiting.first): false])
        }
    }

    @Test("a rule the file has as looked at is not left waiting by an older note here")
    func anOlderNoteDoesNotOutliveTheFile() async throws {
        let files = MemoryFiles()
        _ = await invoke(["export-model", "--format", "lsbackup", "/tmp/b"], service: FakeService(configuration: sampleConfiguration()), files: files)
        let probe = FakeService()
        _ = await invoke(["restore-model", "/tmp/b"], service: probe, files: files)
        let id = try #require(probe.configuration.policy.rules.first?.id)
        let target = FakeService()
        target.settingsData = Data(noted.replacingOccurrences(of: "r1", with: id).utf8)
        let run = await invoke(["restore-model", "/tmp/b"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(try approvals(target) == [id: true])
    }

    /// `openconnection-lists` is for a restore in the app. Among the settings it would stay and go into every later backup made here.
    @Test("the notes of the app on its own lists do not become settings", arguments: [#"{"openconnection-settings":{}}"#, #"{"settings":{}}"#])
    func theNotesOnShippedListsAreNotSettings(file: String) throws {
        var defaults = try JSONValue.parse(Data(file.utf8))
        defaults.set("openconnection-lists", to: .object(["apple": .object(["shippedNames": .array([])])]))
        let members = BackupSettings.members(of: defaults, over: .object([:]))
        #expect(members.lookup("openconnection-lists") == nil)
        #expect(members.lookup("settings") != nil)
    }
}
