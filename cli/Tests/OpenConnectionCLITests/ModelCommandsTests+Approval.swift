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

    @Test("a restored rule keeps the dates the file has noted for it")
    func theDatesOfARuleGoThroughABackup() async throws {
        let source = FakeService(configuration: sampleConfiguration())
        source.settingsData = Data(noted.replacingOccurrences(of: "false", with: "true").utf8)
        let files = MemoryFiles()
        _ = await invoke(["export-model", "--format", "lsbackup", "--openconnection-extensions", "/tmp/b"], service: source, files: files)
        let target = FakeService()
        let run = await invoke(["restore-model", "/tmp/b"], service: target, files: files)
        #expect(run.status == 0, "\(run.err)")
        #expect(target.configuration.policy.rules.contains { $0.id == "r1" })
        #expect(try JSONValue.parse(target.settingsData).lookup("rules.r1.created") == .string("2026-01-01T00:00:00Z"))
    }

    @Test("the notes stay within what the service takes, those on waiting rules first")
    func theNotesStayWithinTheSizeLimit() async throws {
        var configuration = sampleConfiguration()
        var rule = try #require(configuration.policy.rules.first)
        configuration.policy.rules = .init(
            (0..<3_000).map { index in
                rule.id = "rule-\(index)-\(UUID().uuidString)"
                rule.isApproved = false
                return rule
            })
        let settings = try JSONValue.parse(Data(#"{"schema":1,"settings":{}}"#.utf8))
        let written = try #require(
            try await BackupSettings.approvalNoted(configuration, over: settings, service: FakeService(), at: Date(timeIntervalSince1970: 0)))
        #expect(written.encoded().count <= ConfigurationWire.maximumSettingsBytes - 16 * 1024)
        guard case .object(let notes)? = written.lookup("rules") else { return #expect(Bool(false), "no notes") }
        #expect(notes.count > 1_000)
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
