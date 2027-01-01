import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// `capture-traffic`, `recrypt-config` and `debug-categories` against the fake service.
struct OtherCommandsTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    @Test("unsupported commands exit with three and say why")
    func unsupportedCommandsExitWithThreeAndSayWhy() async {
        let s = service()
        let c = await invoke(["capture-traffic", "/usr/bin/curl", "-p", "out.pcap"], service: s)
        #expect(c.status == 3)
        #expect(c.err.contains("not supported") && c.err.contains("no packet capture"))
        let v65 = await invoke(["capture-traffic"], service: s).status
        #expect(v65 == 2, "arguments are still checked")
        #expect(s.calls.isEmpty)
        let v68 = await invoke(["capture-traffic", "--help"], service: s).out
        #expect(v68.contains("Not supported"))
    }

    @Test("recrypt sends the current revision and the new key identifier")
    func recryptSendsTheCurrentRevisionAndTheNewKeyIdentifier() async {
        let s = service()
        let run = await invoke(["recrypt-config", "-p", "k2"], service: s)
        #expect(run.status == 0, "\(run.err)")
        #expect(s.calls == ["recrypt(7,k2)"])
        #expect(run.out.contains("key 'k2' (was 'k1')") && run.out.contains("configuration, settings") && run.out.contains("revision 8"), "\(run.out)")
        #expect(run.err.contains("previous key can be removed"))
        let json = await invoke(["recrypt-config", "-j", "--password", "k3", "--expect-revision", "8"], service: s)
        #expect(json.status == 0, "\(json.err)")
        #expect(json.out.contains("\"previousKeyIdentifier\" : \"k2\""), "\(json.out)")
        #expect(s.calls.last == "recrypt(8,k3)")
    }

    @Test("recrypt dry run changes nothing and the current key option is ignored with a note")
    func recryptDryRunChangesNothingAndTheCurrentKeyOptionIsIgnoredWithANote() async {
        let s = service()
        let dry = await invoke(["recrypt-config", "-n", "-p", "k2"], service: s)
        #expect(dry.status == 0)
        #expect(dry.out.contains("Would re-encrypt") && dry.out.contains("revision 7") && dry.out.contains("'k2'"))
        #expect(s.calls == [])
        let ignored = await invoke(["recrypt-config", "-c", "old", "-p", "k2"], service: s)
        #expect(ignored.status == 0)
        #expect(ignored.err.contains("-c is ignored"))
    }

    @Test("a dry run with another revision than the service's fails as the real run would")
    func aDryRunChecksTheExpectedRevision() async {
        let s = service()
        let stale = await invoke(["recrypt-config", "-n", "-p", "k2", "--expect-revision", "3"], service: s)
        #expect(stale.status == 1)
        #expect(stale.out.isEmpty && stale.err.contains("revision 7, not 3"), "\(stale.out + stale.err)")
        let right = await invoke(["recrypt-config", "-n", "-p", "k2", "--expect-revision", "7"], service: s)
        #expect(right.status == 0 && right.out.contains("Would re-encrypt"), "\(right.err)")
        #expect(s.calls == [])
    }

    @Test("recrypt refusals and service errors")
    func recryptRefusalsAndServiceErrors() async {
        let s = service()
        for (args, text) in [
            (["recrypt-config"], "-p <new key identifier>"), (["recrypt-config", "-p", "k2", "/some/file"], "unexpected argument /some/file"),
            (["recrypt-config", "-p", ""], "1 to 128"),
            (["recrypt-config", "-p", "bad\u{1}key"], "printable"), (["recrypt-config", "-p", String(repeating: "k", count: 129)], "1 to 128"),
            (["recrypt-config", "-p", "k2", "--expect-revision", "x"], "needs a number")
        ] {
            let run = await invoke(args, service: s)
            #expect(run.status == 2, "\(args)")
            #expect(run.err.contains(text), "\(run.err)")
        }
        #expect(s.calls == [], "nothing reached the service")
        let same = await invoke(["recrypt-config", "-p", "k1"], service: s)
        #expect(same.status == 1)
        #expect(same.err.contains("different, valid key identifier"), "\(same.err)")
        let stale = await invoke(["recrypt-config", "-p", "k2", "--expect-revision", "3"], service: s)
        #expect(stale.status == 1)
        #expect(stale.err.contains("revision 7"), "\(stale.err)")
        s.failRecryptWith = .unauthorized
        let denied = await invoke(["recrypt-config", "-p", "k2"], service: s)
        #expect(denied.status == 1)
        #expect(denied.err.contains("not authorised"))
        s.failRecryptWith = .invalid("Unknown or unusable key")
        let missing = await invoke(["recrypt-config", "-p", "nokey"], service: s)
        #expect(missing.status == 1)
        #expect(missing.err.contains("Unknown or unusable key"))
    }

    @Test("listing shows levels and filters by name")
    func listingShowsLevelsAndFiltersByName() async {
        let s = service()
        let all = await invoke(["debug-categories"], service: s)
        #expect(all.status == 0)
        #expect(all.out.contains("CATEGORY") && all.out.contains("LEVEL") && all.out.contains("subscriptions") && all.out.contains("notice"), "\(all.out)")
        #expect(all.out.split(separator: "\n").count == 9)
        let named = await invoke(["debug-categories", "dns", "ipc"], service: s)
        #expect(named.out.split(separator: "\n").count == 3)
        let bad = await invoke(["debug-categories", "nonsense"], service: s)
        #expect(bad.status == 2)
        #expect(bad.err.contains("unknown category 'nonsense'") && bad.err.contains("known:"))
        #expect(s.calls.filter { $0.hasPrefix("setLogCategory") } == [])
        let json = await invoke(["debug-categories", "-j", "dns"], service: s)
        #expect(json.out.contains("\"name\" : \"dns\""), "\(json.out)")
    }

    @Test("add delete set and factory reset")
    func addDeleteSetAndFactoryReset() async {
        let s = service()
        let add = await invoke(["debug-categories", "-a", "policy", "dns"], service: s)
        #expect(add.status == 0, "\(add.err)")
        #expect(s.logLevels["policy"] == .debug)
        #expect(s.logLevels["dns"] == .debug)
        #expect(s.logLevels["ipc"] == .notice)
        #expect(add.out.contains("debug"), "the whole new state is printed")
        let level = await invoke(["debug-categories", "-a", "ipc", "--level", "info"], service: s)
        #expect(level.status == 0)
        #expect(s.logLevels["ipc"] == .info)
        let del = await invoke(["debug-categories", "-d", "policy"], service: s)
        #expect(del.status == 0)
        #expect(s.logLevels["policy"] == .notice)
        #expect(s.logLevels["dns"] == .debug)
        let set = await invoke(["debug-categories", "-s", "filter"], service: s)
        #expect(set.status == 0)
        #expect(s.logLevels["filter"] == .debug)
        #expect(s.logLevels.filter { $0.value != .notice }.map(\.key) == ["filter"], "everything else went back to the default")
        let reset = await invoke(["debug-categories", "-f"], service: s)
        #expect(reset.status == 0)
        #expect(s.logLevels.values.allSatisfy { $0 == .notice })
        #expect(s.calls.contains("setLogCategory(*,notice)"))
        let clearAll = await invoke(["debug-categories", "-s"], service: s)
        #expect(clearAll.status == 0, "-s with no names resets everything")
    }

    @Test("debug categories rejects bad use")
    func debugCategoriesRejectsBadUse() async {
        let s = service()
        for (args, text) in [
            (["debug-categories", "-a"], "at least one category"), (["debug-categories", "-d"], "at least one category"),
            (["debug-categories", "-a", "-d", "dns"], "only one of"),
            (["debug-categories", "-f", "dns"], "takes no category names"), (["debug-categories", "-a", "dns", "--level", "loud"], "--level must be"),
            (["debug-categories", "-a", "nonsense"], "unknown category")
        ] {
            let run = await invoke(args, service: s)
            #expect(run.status == 2, "\(args)")
            #expect(run.err.contains(text), "\(args): \(run.err)")
        }
        #expect(s.calls.filter { $0.hasPrefix("setLogCategory") } == [])
        s.logLevels = [:]
    }
}
