import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// `status` answers a script by its exit status, so that may only be 0 while connections are really checked.
struct StatusCommandTests {
    private func service(filter: Bool?, proxy: Bool?, settings: String = "{}") -> FakeService {
        let service = FakeService(configuration: sampleConfiguration())
        service.verification.filterConnected = filter
        service.verification.dnsProxyConnected = proxy
        service.settingsData = Data(settings.utf8)
        return service
    }

    @Test("status succeeds only with the switch on and the filter connected")
    func statusSucceedsOnlyWhileFiltering() async throws {
        let on = await invoke(["status"], service: service(filter: true, proxy: false))
        #expect(on.status == 0, "\(on.err)")
        #expect(on.out.contains("Filter:            on, connected"))
        #expect(on.out.contains("DNS proxy:         not connected"))
        for filter in [false, nil] {
            #expect(await invoke(["status"], service: service(filter: filter, proxy: true)).status == 1)
        }
        let off = await invoke(["status"], service: service(filter: true, proxy: true, settings: #"{"settings":{"general":{"filterEnabled":false}}}"#))
        #expect(off.status == 1)
        #expect(off.out.contains("Filter:            off, connected"))
        #expect(off.err.contains("connections are not checked"))
    }

    @Test("status names what was damaged, and prints JSON")
    func statusNamesWhatWasDamaged() async throws {
        let damaged = service(filter: true, proxy: true)
        damaged.repairs = StorageRepairs(rules: true, settings: false, emptiedLists: ["ads"])
        let text = await invoke(["status"], service: damaged).out
        #expect(text.contains("rules (the version before") && text.contains("blocklist ads") && !text.contains("settings (the version"))
        let json = await invoke(["status", "-j"], service: damaged)
        let report = try JSONDecoder().decode(StatusCommand.Report.self, from: Data(json.out.utf8))
        #expect(report.filtering && report.repairs == damaged.repairs)
        damaged.repairs = StorageRepairs(rules: true, settings: false, emptiedLists: [], afterCrashes: true, pausedLists: ["ads"], serviceFile: true)
        let crashed = await invoke(["status"], service: damaged).out
        #expect(crashed.contains("After crashes:     rules (the version before") && crashed.contains("After crashes:     blocklist ads (off until"))
        #expect(crashed.contains("the service's settings file") && !crashed.contains("Damaged"))
    }
}
