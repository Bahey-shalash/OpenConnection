import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// `policy-file`: nothing without an approved code, a warning before anything gets through, and the way back.
struct PolicyFileCommandTests {
    private let service = FakeService(configuration: sampleConfiguration())
    private let files = MemoryFiles()

    private func write(mode: String = "enforce", _ names: String = "tracker.example\nads.example\n", exceptions: String = "") {
        files["f/policy.json"] = Data(
            """
            {"schemaVersion": 1, "mode": "\(mode)", "profiles": {"home": ["ads"], "cafe": ["ads"]},
             "denyLists": [{"id": "ads", "path": "ads.txt", "format": "domain-subset-v1"}], "exceptions": [\(exceptions)]}
            """.utf8)
        files["f/ads.txt"] = Data(names.utf8)
    }
    private func run(_ arguments: String...) async -> Run { await invoke(["policy-file"] + arguments, service: service, files: files) }
    private func code(_ run: Run) -> String { run.out.components(separatedBy: "--apply ").last.map { String($0.prefix(16)) } ?? "" }
    private var names: [String] {
        service.configuration.policy.rules.filter { $0.groupID == "policy-file:ads" }.compactMap(\.destination?.value).sorted()
    }

    @Test("a folder is checked, compared, applied, changed and taken back")
    func theWholeWay() async throws {
        write()
        let check = await run("f/policy.json")
        #expect(check.out.contains("ads (ads.txt): 2 names") && check.out.contains("Nothing was applied"), "\(check.out)\(check.err)")
        let diff = await run("f/policy.json", "--diff")
        #expect(diff.out.contains("ads (ads.txt): new list") && diff.out.contains("tracker.example (line 1)"), "\(diff.out)\(diff.err)")
        #expect(service.calls.isEmpty)
        let applied = await run("f/policy.json", "--apply", code(diff))
        #expect(applied.status == 0, "\(applied.err)")
        #expect(names == ["ads.example", "tracker.example"])

        write("ads.example\n")
        let less = await run("f/policy.json", "--diff")
        #expect(less.out.contains("1 names no longer blocked by any list"), "\(less.out)")
        #expect(less.out.contains("--allow-unblocking"))
        let refused = await run("f/policy.json", "--apply", code(less))
        #expect(refused.status == 1 && refused.err.contains("--allow-unblocking"), "\(refused.err)")
        #expect(names.count == 2)
        let agreed = await run("f/policy.json", "--apply", code(less), "--allow-unblocking")
        #expect(names == ["ads.example"], "\(agreed.err)")

        #expect(agreed.out.contains("policy-file 'f/previous/policy.json' --apply"), "\(agreed.out)")
        let back = await run("f/previous/policy.json", "--apply", code(agreed))
        #expect(back.status == 0, "\(back.err)")
        #expect(names == ["ads.example", "tracker.example"])
    }

    @Test("a code stands for one change only")
    func aCodeStandsForOneChangeOnly() async {
        write()
        let diff = await run("f/policy.json", "--diff")
        write("other.example\n")
        let late = await run("f/policy.json", "--apply", code(diff))
        #expect(late.status == 1 && late.err.contains("Look at --diff again"), "\(late.err)")
        #expect(service.calls.isEmpty)
    }

    @Test("a preview file, an emptied list and a missing list change nothing")
    func whatCannotBeAppliedChangesNothing() async {
        write(mode: "preview")
        let preview = await run("f/policy.json", "--diff")
        #expect(preview.out.contains("The mode is preview") && !preview.out.contains("--apply"), "\(preview.out)")
        #expect(await run("f/policy.json", "--apply", "0000000000000000").err.contains("mode is preview"))
        write("# empty now\n")
        #expect(await run("f/policy.json", "--diff").err.contains("no name to block"))
        write()
        files["f/ads.txt"] = nil
        #expect(await run("f/policy.json", "--diff").status == 1)
        #expect(service.calls.isEmpty)
    }

    /// Such a list looks empty, so the file to go back to would hold no name.
    @Test("while the service has left a list out, nothing is compared, applied or written")
    func aPausedListStopsEverything() async {
        write()
        service.repairs = StorageRepairs(rules: false, settings: false, emptiedLists: [], pausedLists: ["ads"])
        let commands = [["policy-file", "f/policy.json", "--diff"], ["policy-file", "f/policy.json", "--apply", "0000000000000000"], ["export-model"]]
        for command in commands {
            let result = await invoke(command, service: service, files: files)
            #expect(result.status == 1 && result.err.contains("the rules are not complete") && result.out.isEmpty, "\(command): \(result.err)")
        }
        #expect(service.calls.isEmpty)
    }

    @Test("the names it would newly block are looked for in recent history")
    func recentHistoryIsLookedAt() async {
        write()
        service.destinations = ["x.tracker.example", "fine.example"].map {
            TrafficDestinationRow(
                process: "/usr/bin/curl", host: $0, firstSeen: 1_799_990_000, lastSeen: 1_799_999_000, connections: 1, allowed: 1, denied: 0, bytesIn: 0,
                bytesOut: 0)
        }
        let diff = await run("f/policy.json", "--diff")
        #expect(diff.out.contains("x.tracker.example (curl)") && !diff.out.contains("fine.example"), "\(diff.out)")
        #expect(service.destinationQueries.first?.windowSeconds == 604_800)
        let json = await run("f/policy.json", "--diff", "--json")
        #expect(json.out.contains("\"newlyBlocked\"") && json.out.contains("\"unblocks\" : false"), "\(json.out)")
    }

    @Test("a history too long to read whole is not reported as holding nothing that would be blocked")
    func aLongHistoryIsNotSaidToBeReadWhole() async {
        write()
        func row(_ host: String, seen: Int64) -> TrafficDestinationRow {
            TrafficDestinationRow(
                process: "/usr/bin/curl", host: host, firstSeen: seen, lastSeen: seen, connections: 1, allowed: 1, denied: 0, bytesIn: 0, bytesOut: 0)
        }
        service.destinations = (0..<5_000).map { row("h\($0).fine.example", seen: 1_799_999_000) }
        #expect(await run("f/policy.json", "--diff").out.contains("Nothing in the last 7 days of history would have been blocked"))
        service.destinations?.append(row("x.tracker.example", seen: 1_799_990_000))
        let diff = await run("f/policy.json", "--diff")
        #expect(!diff.out.contains("Nothing in the last 7 days") && diff.out.contains("only the latest 5000"), "\(diff.out)\(diff.err)")
    }

    @Test("names that an allow rule covers too are said, with the rule")
    func namesAnAllowRuleCoversAreSaid() async {
        write()
        service.configuration.policy.rules.append(Rule(id: "mine", action: .allow, destination: Destination(.host, "ok.ads.example")))
        let diff = await run("f/policy.json", "--diff")
        #expect(diff.out.contains("1 names that an allow rule covers too") && diff.out.contains("ok.ads.example (rule mine)"), "\(diff.out)\(diff.err)")
        #expect(await run("f/policy.json", "--diff", "--json").out.contains("\"alsoAllowedByRules\""))
    }

    @Test("a name is looked up in the folder alone")
    func aNameIsLookedUpInTheFolder() async {
        write(exceptions: #"{"id": "ok", "domain": "ok.ads.example", "lists": ["ads"], "profiles": ["home"]}"#)
        #expect(await run("f/policy.json", "--name", "x.ads.example").out.contains("ads: blocks x.ads.example with ads.example (ads.txt, line 2)"))
        #expect(await run("f/policy.json", "-n", "ok.ads.example", "-p", "home").out.contains("No list of the folder blocks"))
        #expect(await run("f/policy.json", "-n", "ok.ads.example", "-p", "cafe").out.contains("Blocked by: ads"))
        #expect(await run("f/policy.json", "-n", "ok.ads.example", "-p", "nowhere").status == 1)
        #expect(service.calls.isEmpty)
    }

    @Test("lists in force are written once and never over other files")
    func listsInForceAreWritten() async throws {
        #expect(await run("out/policy.json", "--export").err.contains("--list"))
        write()
        _ = await run("f/policy.json", "--apply", code(await run("f/policy.json", "--diff")))
        let export = await run("out/policy.json", "--export")
        #expect(export.status == 0, "\(export.err)")
        #expect(files["out/ads.txt"].map { String(decoding: $0, as: UTF8.self) } == "ads.example\ntracker.example\n")
        #expect(await run("out/policy.json", "--diff").out.contains("Nothing to change."))
        #expect(await run("out/other.json", "--export").err.contains("there is a file ads.txt already"))
        let twice = await run("twice/policy.json", "--export", "--list", "policy-file:ads", "--list", "policy-file:ads")
        #expect(twice.status == 0 && files["twice/ads.txt"] != nil, "a list named twice is written once: \(twice.err)")
    }

    @Test("an exported list holds no public suffix, which a list file refuses")
    func anExportLeavesPublicSuffixesOut() async {
        service.configuration.policy.groups?.append(RuleGroup(id: "imported", isBlocklist: true, name: "Imported"))
        for (id, name) in [("s1", "co.uk"), ("s2", "tracker.example")] {
            var rule = Rule(id: id, action: .deny, destination: Destination(.domain, name))
            rule.groupID = "imported"
            service.configuration.policy.rules.append(rule)
        }
        let export = await run("out/policy.json", "--export", "--list", "imported")
        #expect(export.status == 0 && export.err.contains("1 name that a list file cannot hold"), "\(export.err)")
        #expect(await run("out/policy.json").status == 0, "the folder just written can be read")
        #expect(await run("out/policy.json", "--name", "shop.co.uk").out.contains("No list of the folder blocks"))
    }

    @Test("a name that gets through only in a profile needs the same agreement")
    func aNameThatGetsThroughInAProfileNeedsAgreement() async {
        write()
        _ = await run("f/policy.json", "--apply", code(await run("f/policy.json", "--diff")))
        var other = RuleGroup(id: "other", isBlocklist: true)
        other.disabledInProfiles = ["cafe"]
        service.configuration.policy.groups?.append(other)
        service.configuration.policy.rules += BlocklistParser.rules(for: ["tracker.example"], groupID: "other")
        write("ads.example\n")
        let diff = await run("f/policy.json", "--diff")
        #expect(diff.out.contains("1 names that get through where the lists that still have them are off"), "\(diff.out)\(diff.err)")
        #expect(!diff.out.contains("no longer blocked by any list"), "\(diff.out)")
        #expect(await run("f/policy.json", "--apply", code(diff)).err.contains("--allow-unblocking"))
        #expect(names.count == 2)
        #expect(await run("f/policy.json", "--diff", "--json").out.contains("\"partlyUnblocked\""))
    }

    @Test("a name with every site of a country below it is named by the check and the comparison, and left out")
    func aPublicSuffixIsNamedBeforeAnythingIsApproved() async {
        write("ads.example\nco.uk\n")
        let check = await run("f/policy.json")
        #expect(check.out.contains("1 names") && check.out.contains("line 2: co.uk would block every site under it"), "\(check.out)")
        let diff = await run("f/policy.json", "--diff")
        #expect(diff.out.contains("line 2: co.uk would block every site under it"), "\(diff.out)")
        #expect(await run("f/policy.json", "--apply", code(diff)).status == 0)
        #expect(names == ["ads.example"])
    }

    @Test("options that do not go together are refused", arguments: [["-n", "a.example", "-d"], ["-p", "home"], ["-j"], ["--allow-unblocking"], ["-l", "x"]])
    func wrongOptionsAreRefused(arguments: [String]) async {
        write()
        #expect(await invoke(["policy-file", "f/policy.json"] + arguments, service: service, files: files).status == 2)
    }
}
