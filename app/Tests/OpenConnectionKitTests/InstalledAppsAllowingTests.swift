import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// BUG-CFG-05: a failure part way through "Allow Apps Already Installed" leaves only the apps without a rule in the sheet.
struct InstalledAppsAllowingTests {
    private struct Refused: Error {}
    private func app(_ n: String, chosen: Bool = true) -> InstalledAppsSheet.Candidate {
        .init(id: n, name: n, executable: "/Applications/\(n).app/x", signature: nil, chosen: chosen)
    }

    @Test("a failure adds nothing and keeps every app")
    func failureAddsNothingAndKeepsEveryApp() {
        var attempts: [[String]] = []
        let outcome = InstalledAppsAllowing.run([app("A"), app("B"), app("C"), app("D", chosen: false)]) { chosen in
            attempts.append(chosen.map(\.id))
            throw Refused()
        }
        #expect(attempts == [["A", "B", "C"]], "one call with every ticked app")
        #expect(outcome.remaining.map(\.id) == ["A", "B", "C", "D"])
        #expect(outcome.error != nil)
    }

    @Test("a rule that decides about the whole app keeps it out of the list, by path or by signature, allow or block")
    func decidedAppsAreNotOffered() {
        let mail = AppSubject(path: "/Applications/Mail.app/x", codeIdentifier: "com.example.mail", teamIdentifier: "TEAM")
        func rule(_ action: Action, _ edit: (inout Rule) -> Void = { _ in }) -> Rule {
            var r = Rule(id: "r", action: action)
            r.process = mail.pattern(pathOnly: false)
            edit(&r)
            return r
        }
        func isDecided(_ r: Rule) -> Bool {
            InstalledAppsAllowing.isDecided(mail, by: [r], groups: [], now: Date(timeIntervalSince1970: 1000))
        }
        #expect(isDecided(rule(.deny)), "blocked by its signature")
        #expect(isDecided(rule(.allow)), "allowed by its signature")
        #expect(isDecided(rule(.deny) { $0.process = IdentityPattern(path: mail.path) }), "blocked by its path")
        #expect(!isDecided(rule(.deny) { $0.destination = Destination(.host, "a.example") }), "only one site is blocked")
        #expect(!isDecided(rule(.allow) { $0.enabled = false }), "switched off")
        #expect(!isDecided(rule(.allow) { $0.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 999)) }), "over")
        #expect(!isDecided(rule(.deny) { $0.process = IdentityPattern(path: "/Applications/Other.app/x") }), "another app")
        #expect(!InstalledAppsAllowing.isDecided(mail, by: [], groups: [], now: .now), "no rule at all")
    }

    @Test("an app reached through a link is named by its real program")
    func linkedAppIsNamedByItsRealProgram() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let real = folder.appendingPathComponent("elsewhere/Browser.app")
        try files.createDirectory(at: real.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Browser"], format: .xml, options: 0)
        try info.write(to: real.appendingPathComponent("Contents/Info.plist"))
        let program = real.appendingPathComponent("Contents/MacOS/Browser")
        #expect(files.createFile(atPath: program.path, contents: Data(), attributes: [.posixPermissions: 0o755]))
        let link = folder.appendingPathComponent("Browser.app")
        try files.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(InstalledAppsAllowing.program(ofAppAt: link) == RuleDraft.programPath(program.path))
    }

    @Test("Space ticks the picked row only while the search shows it")
    func spaceTicksOnlyAShownRow() {
        var apps = [app("Mail", chosen: false)]
        #expect(!InstalledAppsAllowing.toggle("Mail", in: &apps, search: "xcode"))
        #expect(!apps[0].chosen)
        #expect(InstalledAppsAllowing.toggle("Mail", in: &apps, search: "ma"))
        #expect(apps[0].chosen)
    }

    @Test("a ticked app may reach any place, as with Allowed on the Apps page, and nobody gets in to it")
    func tickedAppMayConnectButNotBeReached() throws {
        let path = "/Applications/Mail.app/x"
        let signature = CodeSignatureInfo(identifier: "com.example.mail", teamIdentifier: "TEAM")
        let mail = InstalledAppsSheet.Candidate(id: "Mail", name: "Mail", executable: path, signature: signature, chosen: true)
        let subject = AppSubject(path: path, signature: signature)
        for pathOnly in [false, true] {
            let rule = InstalledAppsAllowing.rule(for: mail, pathOnly: pathOnly)
            #expect(rule.process == subject.claimedPattern(pathOnly: pathOnly))
            #expect(rule.process?.path == (pathOnly ? path : nil))
            let unchecked = InstalledAppsAllowing.rule(for: mail, seen: .seen(path, as: nil), pathOnly: pathOnly)
            #expect(unchecked.process == IdentityPattern(path: path), "the filter would not match its signature")
            var engine = try PolicyEngine(policy: Policy(rules: RuleList([rule]), mode: .silentDeny))
            func answer(_ direction: Direction) -> Action {
                engine.evaluate(
                    Flow(
                        id: "\(direction)", process: subject.process, userID: getuid(), direction: direction, transport: .tcp,
                        remoteAddress: "192.0.2.9", remotePort: 443, timestamp: Date(timeIntervalSince1970: 1000))
                ).action
            }
            #expect(answer(.outgoing) == .allow)
            #expect(answer(.incoming) == .deny)
        }
    }

    @Test("success adds every ticked app once")
    func successAddsEveryTickedAppOnce() {
        var added: [String] = []
        let outcome = InstalledAppsAllowing.run([app("A"), app("B", chosen: false), app("C")]) { added += $0.map(\.id) }
        #expect(added == ["A", "C"])
        #expect(outcome.error == nil)
        #expect(outcome.remaining.map(\.id) == ["B"])
    }
}
