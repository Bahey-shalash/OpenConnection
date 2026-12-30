import PolicyCore
import Testing
import os
@testable import OpenConnectionKit

/// Names for rules that hold only a signature.
struct KnownProgramsTests {
    private let chrome = IdentityPattern(codeIdentifier: "com.example.browser", teamIdentifier: "TEAM", requireTrustedSignature: true)

    @Test("an installed app is found by its identifier, once")
    func installedAppIsFoundByItsIdentifierOnce() {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let programs = KnownPrograms { id in
            asked.withLock { $0 += 1 }
            return id == "com.example.browser" ? "/Applications/Browser.app" : nil
        }
        let gone = IdentityPattern(codeIdentifier: "com.example.gone", teamIdentifier: "TEAM")
        for _ in 0..<3 {
            #expect(programs.path(of: chrome) == "/Applications/Browser.app")
            #expect(programs.path(of: gone) == nil)
        }
        #expect(asked.withLock { $0 } == 2)
    }

    @Test("a program that was seen wins over an app with the same identifier, but only with its own team")
    func seenProgramWinsWithItsOwnTeam() {
        let programs = KnownPrograms { _ in "/Applications/Other.app" }
        programs.learn(identifier: "com.example.browser", team: "TEAM", path: "/opt/Browser.app/Contents/MacOS/Browser")
        programs.learn(identifier: "com.example.tool", team: nil, path: "/tmp/fake")
        #expect(programs.path(of: chrome) == "/opt/Browser.app/Contents/MacOS/Browser")
        #expect(programs.path(of: IdentityPattern(codeIdentifier: "com.example.browser", teamIdentifier: "ELSE")) == "/Applications/Other.app")
        #expect(programs.path(of: IdentityPattern(codeIdentifier: "com.example.tool")) == "/Applications/Other.app")
    }

    @Test("a rule by path keeps its path, and a rule for any program has none")
    func ruleByPathKeepsItsPath() {
        let programs = KnownPrograms { _ in "/Applications/Other.app" }
        #expect(programs.path(of: IdentityPattern(path: "/usr/bin/ssh", codeIdentifier: "com.apple.ssh")) == "/usr/bin/ssh")
        #expect(programs.path(of: nil) == nil)
        #expect(programs.path(of: IdentityPattern(requireTrustedSignature: true)) == nil)
    }

    @Test("a tool outside an app is found among the programs that were online, and the search ends there") @MainActor
    func toolIsFoundAmongTheProgramsThatWereOnline() async {
        let programs = KnownPrograms { _ in nil }
        let tool = IdentityPattern(codeIdentifier: "com.example.toold", teamIdentifier: "TEAM")
        var read: [String] = []
        let signature: (String) async -> CodeSignatureInfo? = { path in
            read.append(path)
            return path == "/opt/toold" ? CodeSignatureInfo(identifier: "com.example.toold", teamIdentifier: "TEAM") : CodeSignatureInfo()
        }
        let paths = ["/usr/libexec/nsurlsessiond", "/opt/first", "/opt/toold", "/opt/last"]
        #expect(await programs.find([tool], among: paths, read: signature))
        #expect(read == ["/opt/first", "/opt/toold"])
        #expect(programs.path(of: tool) == "/opt/toold")
        #expect(await programs.find([tool], among: paths, read: signature) == false)
        #expect(read.count == 2, "nothing is missing any more")
    }

    @Test("the Rules page shows the name of a program that a rule names by its signature") @MainActor
    func rulesPageShowsTheName() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let screen = graph.rulesScreen
        // An identifier of its own: the app's names are shared by all tests.
        let id = "com.example.rules-page-tool"
        var rule = domainRule(.deny, "example.com")
        rule.process = IdentityPattern(codeIdentifier: id, teamIdentifier: "TEAM", requireTrustedSignature: true)
        try graph.store.repository.add(rule, approved: true)
        #expect(screen.list(.all).map(\.processName) == [id])
        screen.seenPrograms = { ["/opt/rulestool"] }
        screen.readSignature = { _ in CodeSignatureInfo(identifier: id, teamIdentifier: "TEAM") }
        await screen.findPrograms()
        #expect(screen.list(.all).map(\.processName) == ["rulestool"])
    }
}
