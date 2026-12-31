import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// `CLI.run`: the global options, the help and how a failing command ends.
struct CLITests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    @Test("version and overview help")
    func versionAndOverviewHelp() async {
        let s = service()
        let v1 = await invoke(["--version"], service: s)
        let v = v1
        #expect(v.status == 0)
        #expect(v.out.hasPrefix("openconnection"))
        let v2 = await invoke(["--help"], service: s)
        let h = v2
        #expect(h.status == 0)
        for name in ["export-model", "restore-model", "update-rule-groups", "capture-traffic"] { #expect(h.out.contains(name)) }
        let v3 = await invoke([], service: s)
        let none = v3
        #expect(none.status == 2)
        #expect(none.err.contains("usage:"))
        let v4 = await invoke(["frobnicate"], service: s)
        let unknown = v4
        #expect(unknown.status == 2)
        #expect(unknown.err.contains("unknown command"))
        let v5 = await invoke(["log", "--nope"], service: s)
        let bad = v5
        #expect(bad.status == 2)
        let v6 = await invoke(["profile", "--help"], service: s)
        let sub = v6
        #expect(sub.status == 0)
        #expect(sub.out.contains("--activate"))
        #expect(await invoke(["help", "profile"], service: s).out == sub.out)
        #expect(await invoke(["help"], service: s).out == h.out)
        #expect(await invoke(["help", "frobnicate"], service: s).status == 2)
        #expect(s.calls.isEmpty, "help and usage errors never touch the service")
    }

    @Test("user option only accepts the callers user")
    func userOptionOnlyAcceptsTheCallersUser() async {
        let s = service()
        let v7 = await invoke(["-u", "alice", "restrictions"], service: s)
        let ok = v7
        #expect(ok.status == 0, "\(ok.err)")
        let v8 = await invoke(["--user", "501", "restrictions"], service: s)
        let numeric = v8
        #expect(numeric.status == 0)
        let v9 = await invoke(["-u", "bob", "restrictions"], service: s)
        let other = v9
        #expect(other.status == 1)
        #expect(other.err.contains("cannot act for user 502"))
        let v10 = await invoke(["-u", "nobody", "restrictions"], service: s)
        let ghost = v10
        #expect(ghost.status == 2)
    }

    /// A global cluster that ends in a valued option takes the next argument, as `-u root` does.
    @Test("global cluster ending in a valued option takes its value")
    func globalClusterEndingInAValuedOptionTakesItsValue() async {
        let s = service()
        let version = await invoke(["-vu", "root", "log-traffic"], service: s)
        #expect(version.status == 0, "\(version.err)")
        #expect(version.out.hasPrefix(CLI.version), "\(version.out)")
        let missing = await invoke(["-vu"], service: s)
        #expect(missing.status == 2)
        #expect(missing.err.contains("option -u needs a value"), "\(missing.err)")
    }

    @Test("service errors are explained and exit one")
    func serviceErrorsAreExplainedAndExitOne() async {
        for (error, text) in [
            (AgentClientError.disconnected, "closed the connection"), (.timedOut, "did not answer"), (.service(.unauthorized), "not authorised"),
            (.service(.unavailable), "does not provide"), (.service(.invalid("bad")), "refused the request: bad"),
            (.service(.revisionConflict(current: 3)), "revision 3")
        ] {
            #expect(Format.describe(error).contains(text), "\(error)")
        }
        let s = service()
        s.failNextUpdateWith = .storageFailure
        let v71 = await invoke(["rulegroup", "-e", "apple"], service: s)
        let r = v71
        #expect(r.status == 1)
        #expect(r.err.contains("could not save"))
    }

    @Test("every Little Snitch command exists with its option names")
    func everyLittleSnitchCommandExistsWithItsOptionNames() {
        let littleSnitch: [String: [String]] = [
            "capture-traffic": ["via", "pcap"], "debug-categories": ["add", "delete", "set", "factory-reset"], "export-model": [],
            "list-preferences": ["global-only", "user-only"], "log": ["last", "stream", "json"], "log-traffic": ["begin-date", "end-date", "stream"],
            "profile": ["activate", "deactivate-all"], "read-preference": [], "recrypt-config": ["current-password", "password"],
            "restore-model": ["list-users", "map-users", "password", "preserve-terminal-access"], "restrictions": [],
            "rulegroup": ["enable", "disable"], "update-rule-groups": ["apple-apps", "third-party-apps"], "write-preference": ["remove"]
        ]
        for (name, options) in littleSnitch {
            guard let c = CLI.commands.first(where: { $0.spec.name == name }) else {
                Issue.record("missing \(name)")
                continue
            }
            for o in options { #expect(c.spec.options.contains { $0.long == o }, "\(name) lacks --\(o)") }
        }
        #expect(CLI.commands.count == littleSnitch.count + 13, "Little Snitch's commands plus our own")
        #expect(CLI.commands.contains { $0.spec.name == "list-exception" })
        #expect(CLI.commands.contains { $0.spec.name == "accept-statistics-rollback" })
        #expect(CLI.commands.contains { $0.spec.name == "dns-log" })
        #expect(CLI.commands.contains { $0.spec.name == "erase-history" })
    }
}
