import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionCLI

/// Faults found by going through every command (31 December 2026).
struct AuditRegressionTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    @Test("a byte threshold above a million is accepted")
    func largeByteThreshold() async {
        let s = service()
        let run = await invoke(["log-traffic", "-b", "2027-01-01", "--min-bytes", "5000000"], service: s)
        #expect(run.status == 0, "\(run.err)")
        #expect(s.queries.last?.minTotalBytes == 5_000_000)
        #expect(await invoke(["log-traffic", "-b", "2027-01-01", "--min-bytes", "x"], service: s).err.contains("whole number of bytes"))
    }

    @Test("a burst larger than one page is followed without gaps")
    func streamKeepsEveryEntryOfABurst() async {
        let s = service()
        s.dnsEntries = [Wire.dnsEntry(1, "first.example", time: 1_800_000_000)]
        s.onDNSLog = { poll in
            if poll == 1 { s.dnsEntries += (2...8).map { Wire.dnsEntry(UInt64($0), "burst\($0).example", time: 1_800_000_000) } }
        }
        let run = await invoke(["dns-log", "-s", "--count", "2", "--limit", "3"], service: s)
        #expect(run.status == 0, "\(run.err)")
        for number in 2...8 { #expect(run.out.contains("burst\(number).example"), "entry \(number)") }
    }

    @Test("an option a mode would ignore is refused")
    func ignoredOptionsAreRefused() async {
        for arguments in [
            ["dns-log", "-m", "--stream"], ["dns-log", "-m", "--name", "a"], ["dns-log", "--count", "2"], ["log", "--count", "2"],
            ["log", "--interval", "1"], ["log-traffic", "-b", "2027-01-01", "--count", "2"], ["rulegroup", "--profile", "Work"],
            ["debug-categories", "--level", "info"], ["update-rule-groups", "--schedule", "weekly", "--force"]
        ] {
            let run = await invoke(arguments, service: service())
            #expect(run.status == 2, "\(arguments): \(run.out)\(run.err)")
        }
    }

    @Test("writing below a single value changes nothing")
    func writingBelowAValueIsRefused() async {
        let s = service()
        s.settingsData = Data(#"{"settings":{"dnsProxy":"{}","security":{"programAccess":[]}}}"#.utf8)
        let before = s.settingsData
        for key in ["settings.dnsProxy.source", "settings.security.programAccess.extra"] {
            let run = await invoke(["write-preference", key, "1"], service: s)
            #expect(run.status == 1, "\(key): \(run.out)")
            #expect(run.err.contains("is a single value"), "\(run.err)")
        }
        #expect(s.settingsData == before)
        #expect(await invoke(["write-preference", "settings.security.new", "1"], service: s).status == 0)
    }
}
