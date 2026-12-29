import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionCLI

/// `list-exception`: adding, listing and removing the names a blocklist leaves out.
struct ListExceptionCommandTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }
    private func exceptions(_ service: FakeService) -> [ListException]? { service.configuration.policy.groups?.first { $0.id == "blk" }?.exceptions }

    @Test("adding, listing and removing an exception")
    func addingListingAndRemovingAnException() async {
        let s = service()
        let empty = await invoke(["list-exception"], service: s)
        #expect(empty.out == "No list exceptions.\n")
        let plain = await invoke(["list-exception", "--add", "Login.Example.com.", "--list", "ad blocklist"], service: s)
        #expect(plain.status == 0, "\(plain.err)")
        #expect(plain.out == "Ad Blocklist no longer blocks login.example.com. ID: login.example.com\n")
        let limited = await invoke(
            ["list-exception", "-a", "login.example.com", "-l", "blk", "-p", "Cafe", "-u", "2027-06-01", "--subdomains"], service: s)
        #expect(limited.out.contains("and the names below it in Cafe until 2027-06-01 00:00:00. ID: login.example.com-2"), "\(limited.out)")
        #expect(exceptions(s)?.map(\.id) == ["login.example.com", "login.example.com-2"])
        #expect(exceptions(s)?.last?.profiles == ["cafe"])
        #expect(exceptions(s)?.last?.includesSubdomains == true)
        let list = await invoke(["list-exception"], service: s)
        #expect(list.out.contains("you remove it") && list.out.contains("Cafe") && list.out.contains("login.example.com and below"), "\(list.out)")
        let json = await invoke(["list-exception", "-j"], service: s)
        #expect(json.out.contains("\"ended\" : false"), "\(json.out)")
        let removed = await invoke(["list-exception", "-r", "login.example.com", "-r", "login.example.com-2"], service: s)
        #expect(removed.status == 0, "\(removed.err)")
        #expect(exceptions(s) == nil)
    }

    @Test("a list goes by the name the app gave it")
    func aListGoesByTheNameTheAppGaveIt() async {
        let s = service()
        s.settingsData = Data(#"{"groups":{"blk":{"name":"Trackers"}}}"#.utf8)
        let added = await invoke(["list-exception", "-a", "a.example.com", "-l", "trackers"], service: s)
        #expect(added.out.hasPrefix("Trackers no longer blocks a.example.com"), "\(added.out)\(added.err)")
        let list = await invoke(["list-exception"], service: s)
        #expect(list.out.contains("Trackers"), "\(list.out)")
    }

    @Test("an exception whose date has passed is listed as ended")
    func anEndedExceptionIsListedAsEnded() async {
        let s = service()
        _ = await invoke(["list-exception", "-a", "a.example.com", "-l", "blk", "-u", "2027-06-01"], service: s)
        let later = await invoke(["list-exception"], service: s, now: Date(timeIntervalSince1970: 1_900_000_000))
        #expect(later.out.contains("(ended)"), "\(later.out)")
    }

    @Test(
        "a wrong call changes nothing",
        arguments: [
            ["-a", "a.example.com"], ["-a", "a.example.com", "-l", "apple"], ["-a", "a.example.com", "-l", "blk", "-p", "nowhere"],
            ["-a", "com", "-l", "blk"], ["-a", "192.0.2.1", "-l", "blk"], ["-a", "https://a.example.com", "-l", "blk"],
            ["-a", "a.example.com", "-l", "blk", "-u", "2020-01-01"], ["-a", "a.example.com", "-l", "blk", "-u", "tomorrow"],
            ["-a", "a.example.com", "-l", "blk", "-r", "x"], ["-r", "missing"], ["-p", "Cafe"], ["-s"]
        ])
    func aWrongCallChangesNothing(arguments: [String]) async {
        let s = service()
        let run = await invoke(["list-exception"] + arguments, service: s)
        #expect(run.status != 0)
        #expect(!run.err.isEmpty)
        #expect(s.calls.isEmpty)
    }
}
