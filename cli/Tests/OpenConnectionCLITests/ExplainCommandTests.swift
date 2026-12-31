import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// `explain`: what it asks the service and how it words the answer.
struct ExplainCommandTests {
    private let entry = ExplainedRule(ruleID: "e1", action: .deny, groupID: "blk", groupName: "Ad Blocklist", isBlocklist: true, destination: "example.com")
    private func service(_ change: (inout ExplainReply) -> Void = { _ in }) -> FakeService {
        let service = FakeService(configuration: sampleConfiguration())
        var reply = ExplainReply(
            revision: 7, activeProfileID: nil, mode: .interactive, lookup: ExplainedLookup(blockingEnabled: true, blockedBy: entry),
            connection: ExplainedVerdict(action: .deny, rule: entry, reason: "r"),
            connectionOtherwise: ExplainedVerdict(action: .ask, reason: "Interactive mode"),
            matching: [entry, ExplainedRule(ruleID: "r2", action: .allow, destination: "example.com")], exceptions: [], addressRulesChecked: false)
        change(&reply)
        service.explanation = reply
        return service
    }

    @Test("a blocked name is explained with its list, what happens without it and the way out")
    func aBlockedNameIsExplained() async {
        let run = await invoke(["explain", "Ads.Example.com."], service: service())
        #expect(
            run.out == """
                Name lookup: blocked by blocklist Ad Blocklist (entry example.com). A program that asks the system for ads.example.com gets no address.
                  Without that: answered.
                Connection: blocked by blocklist Ad Blocklist (entry example.com).
                  Without that: asked about by no rule (Interactive mode).
                  Also matches: rule r2 for example.com (allow).
                Rules about a program were not considered; name one with --app.
                Rules about IP addresses were not considered; give one with --address.
                To leave only this name out of what blocks it: openconnection list-exception --add ads.example.com --list 'Ad Blocklist'

                """, "\(run.err)")
    }

    @Test("a list goes by the name the app gave it")
    func aListGoesByTheNameTheAppGaveIt() async {
        let s = service()
        s.settingsData = Data(#"{"groups":{"blk":{"name":"Trackers"}}}"#.utf8)
        let run = await invoke(["explain", "ads.example.com"], service: s)
        #expect(run.out.contains("blocked by blocklist Trackers (entry example.com)") && !run.out.contains("Ad Blocklist"), "\(run.out)\(run.err)")
        let json = await invoke(["explain", "ads.example.com", "-j"], service: s)
        #expect(json.out.contains("Trackers") && !json.out.contains("Ad Blocklist"), "\(json.out)")
    }

    @Test("the suggested command names a list by its ID when its name is not enough")
    func aNameThatIsNotUniqueIsNotSuggested() async {
        let s = service()
        s.configuration.policy.groups?.append(RuleGroup(id: "other", isBlocklist: true, name: "ad blocklist"))
        let twice = await invoke(["explain", "ads.example.com"], service: s)
        #expect(twice.out.contains("--list 'blk'"), "\(twice.out)")
        s.settingsData = Data(#"{"groups":{"blk":{"name":"other"}}}"#.utf8)
        let anID = await invoke(["explain", "ads.example.com"], service: s)
        #expect(anID.out.contains("--list 'blk'"), "that name is the ID of another list: \(anID.out)")
    }

    @Test("the request carries the program, address, port and protocol")
    func theRequestCarriesTheOptions() async throws {
        let s = service { $0.addressRulesChecked = true }
        let run = await invoke(
            ["explain", "a.example", "--app", "/Applications/Example.app", "-i", "192.0.2.5", "-p", "53", "-u", "-j"], service: s)
        #expect(run.status == 0, "\(run.err)")
        #expect(run.out.contains("\"revision\" : 7"), "\(run.out)")
        let request = try #require(s.explainRequests.first)
        #expect(request.host == "a.example")
        #expect(request.address == "192.0.2.5")
        #expect(request.port == 53)
        #expect(request.transport == .udp)
        #expect(request.process?.codeIdentifier == "com.example.app")
    }

    @Test("an address, an exception and switched-off blocking are worded")
    func otherAnswersAreWorded() async {
        let numeric = service {
            $0.lookup = nil
            $0.connection = ExplainedVerdict(action: .allow, reason: "Filter is off")
            $0.connectionOtherwise = nil
            $0.matching = []
        }
        let address = await invoke(["explain", "192.0.2.5"], service: numeric)
        #expect(address.out.hasPrefix("Connection: allowed by no rule (Filter is off).\n"), "\(address.out)")
        #expect(numeric.explainRequests.first?.address == "192.0.2.5")
        #expect(numeric.explainRequests.first?.host == nil)
        let off = service {
            $0.lookup = ExplainedLookup(blockingEnabled: false)
            $0.exceptions = [ExplainedException(groupID: "blk", exception: ListException(id: "x", name: "a.example"))]
        }
        let name = await invoke(["explain", "a.example"], service: off)
        #expect(name.out.contains("not checked, because blocking by name is off"), "\(name.out)")
        #expect(name.out.contains("Exception in effect: blk leaves out a.example (ID x)."), "\(name.out)")
    }

    @Test("a name blocked for what it points to says so, and one never seen is not called free")
    func namesBehindAnAliasAreWorded() async {
        let own = ExplainedRule(ruleID: "r9", action: .deny, destination: "cdn.example")
        let blocked = service {
            $0.lookup = ExplainedLookup(
                blockingEnabled: true, blockedBy: self.entry, otherwiseBlockedBy: own, aliases: ["x.ads.example", "y.cdn.example"],
                blockedAlias: "x.ads.example",
                otherwiseBlockedAlias: "y.cdn.example")
        }
        let run = await invoke(["explain", "www.shop.example"], service: blocked)
        #expect(run.out.contains("because www.shop.example points to x.ads.example. A program"), "\(run.out)")
        #expect(run.out.contains("  Without that: blocked by rule r9 for cdn.example, because www.shop.example points to y.cdn.example.\n"), "\(run.out)")
        #expect(run.out.contains("list-exception --add www.shop.example"), "an exception for the asked name lets its alias through")
        let seen = await invoke(
            ["explain", "a.example"], service: service { $0.lookup = ExplainedLookup(blockingEnabled: true, aliases: ["b.example", "c.example"]) })
        #expect(seen.out.contains("Name lookup: answered, also with what it pointed to in the last lookup seen: b.example, c.example.\n"), "\(seen.out)")
        let unseen = await invoke(["explain", "a.example"], service: service { $0.lookup = ExplainedLookup(blockingEnabled: true) })
        #expect(unseen.out.contains("a.example itself is not blocked. If it points to a name that is, the lookup is blocked"), "\(unseen.out)")
    }

    @Test("the profile in force, the end of an exception and the profiles it is limited to are said")
    func theProfileAndTheEndOfAnExceptionAreSaid() async {
        let s = service {
            $0.activeProfileID = "home"
            let exception = ListException(id: "x", name: "a.example", profiles: ["home", "gone"], expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
            $0.exceptions = [ExplainedException(groupID: "blk", exception: exception)]
        }
        s.configuration.profiles = [Profile(id: "home", name: "At Home")]
        let run = await invoke(["explain", "a.example"], service: s)
        let end = Format.timestamp(Date(timeIntervalSince1970: 1_800_000_000), zone: TimeZone(identifier: "UTC")!)
        #expect(run.out.hasPrefix("Profile in force: At Home.\n"), "\(run.out)")
        #expect(run.out.contains("leaves out a.example until \(end), only in At Home, gone (ID x)."), "\(run.out)")
    }

    @Test(
        "a wrong call asks nothing",
        arguments: [
            [], ["https://a.example"], ["a.example", "b.example"], ["a.example", "-i", "b"], ["192.0.2.5", "-i", "192.0.2.6"], ["a.example", "-p", "0"],
            ["a.example", "-p", "70000"], ["a.example", "-a", "/nowhere"]
        ])
    func aWrongCallAsksNothing(arguments: [String]) async {
        let s = service()
        let run = await invoke(["explain"] + arguments, service: s)
        #expect(run.status != 0)
        #expect(s.explainRequests.isEmpty)
    }

    /// The filter names a running program by the file it runs from, so a rule that names a link or `/tmp` would never match.
    @Test("a program is named by its real file, whatever path leads to it")
    func aProgramIsNamedByItsRealFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-cli-program-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appendingPathComponent("tool").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/usr/bin/true")
        #expect(try ProgramIdentity.read(path: link).path == "/usr/bin/true")
        // The temporary folder is under /var, which is a link to /private/var.
        let script = folder.appendingPathComponent("script").path
        try Data("#!/bin/sh\n".utf8).write(to: URL(fileURLWithPath: script))
        let real = try ProgramIdentity.read(path: script).path
        #expect(real.hasPrefix("/private/var/") && real.hasSuffix("/script"), "\(real)")
    }

    @Test("a program on disk is named by its main executable and its signature")
    func aProgramOnDiskIsNamed() throws {
        let tool = try ProgramIdentity.read(path: "/usr/bin/true")
        #expect(tool.path == "/usr/bin/true")
        #expect(tool.codeIdentifier == "com.apple.true")
        let app = try ProgramIdentity.read(path: "/System/Applications/Calculator.app")
        #expect(app.path == "/System/Applications/Calculator.app/Contents/MacOS/Calculator")
        #expect(app.codeIdentifier == "com.apple.calculator")
        #expect(throws: CLIError.self) { try ProgramIdentity.read(path: "/no/such/program") }
        #expect(ProgramIdentity.isApple(path: "/usr/bin/true") && ProgramIdentity.isApple(path: "/System/Applications/Calculator.app"))
        #expect(!ProgramIdentity.isApple(path: "/no/such/program") && !ProgramIdentity.isApple(path: "/etc/hosts"))
    }

    @Test("a list name from outside stays within its line")
    func aListNameStaysWithinItsLine() async {
        let s = service()
        s.settingsData = Data(#"{"groups":{"blk":{"name":"Ads\nConnection: allowed\u001b[2K"}}}"#.utf8)
        let run = await invoke(["explain", "ads.example.com"], service: s)
        #expect(!run.out.contains("\u{1b}") && !run.out.contains("\nConnection: allowed"), "\(run.out.debugDescription)")
    }
}
