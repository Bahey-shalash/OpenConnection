import Foundation
import Testing

@testable import OpenConnectionCLI

/// Words from elsewhere (a file another Mac wrote, a list's title, a quoted argument) in the text output and in error messages.
struct OutsideTextTests {
    private let hostile = "Ads\nEnabled everything\r\u{1b}[2K\u{202E}"

    private func isOneSafeLine(_ text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).count == 1 && !text.unicodeScalars.contains { ["\r", "\u{1b}", "\u{202E}"].contains($0) }
    }

    @Test("the users of a foreign backup are listed a line each, whatever their names hold")
    func userNamesFromABackupStayWithinTheirLine() async throws {
        let files = MemoryFiles()
        let document: [String: Any] = ["bundleVersion": 8015, "users": [["uid": 501, "name": hostile, "fullName": hostile]], "rules": [Any]()]
        try files.write("/tmp/b.lsbackup", JSONSerialization.data(withJSONObject: document), replace: false)
        let run = await invoke(["restore-model", "--format", "lsbackup", "-l", "/tmp/b.lsbackup"], service: FakeService(), files: files)
        #expect(run.status == 0, "\(run.err)")
        let users = run.out.split(separator: "\n").filter { !$0.hasPrefix("Backup written") }
        #expect(users.count == 1 && isOneSafeLine(String(users.first ?? "")), "\(run.out.debugDescription)")
    }

    @Test("a list title cannot write lines of its own when the list is switched off or on")
    func aListTitleStaysWithinItsLine() async throws {
        let s = FakeService(configuration: sampleConfiguration())
        let settings: [String: Any] = ["groups": ["blk": ["name": hostile]]]
        s.settingsData = try JSONSerialization.data(withJSONObject: settings)
        for flag in ["-d", "-e"] {
            let run = await invoke(["rulegroup", flag, "blk"], service: s)
            #expect(run.status == 0 && isOneSafeLine(run.out), "\(flag): \(run.out.debugDescription) \(run.err)")
        }
    }

    @Test("a quoted name cannot start a line of its own in an error message")
    func aQuotedNameStaysWithinTheErrorsLine() async {
        let run = await invoke(["rulegroup", "-e", hostile], service: FakeService(configuration: sampleConfiguration()))
        #expect(run.status != 0 && isOneSafeLine(run.err), "\(run.err.debugDescription)")
    }
}
