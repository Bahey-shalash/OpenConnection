import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// `new-activity`: what it asks for and how it words the answer.
struct NewActivityCommandTests {
    private func row(_ process: String, _ kind: ProgramActivityRow.Kind, usual: Double = 0, servers: Int = 1, updates: [Int64] = []) -> ProgramActivityRow {
        let shown = (0..<min(servers, 1)).map { _ in
            NewServerRow(
                name: "new.example", firstSeen: 1_800_000_000, hosts: 1, connections: 2, allowed: 1, denied: 1, bytesIn: 0, bytesOut: 0, newToUser: true)
        }
        return ProgramActivityRow(
            process: process, kind: kind, firstSeen: 1_700_000_000, usualPerDay: usual, newServerCount: servers, newServers: shown, updates: updates)
    }
    private func service(_ rows: [ProgramActivityRow], recording: Bool = true, start: Int64 = 1_700_000_000) -> FakeService {
        let service = FakeService(configuration: sampleConfiguration())
        service.newActivity = TrafficNewActivity(
            since: 1_800_000_000, until: 1_800_086_400, historyStart: start, recording: recording, programs: rows, programCount: rows.count)
        return service
    }

    @Test("the unusual comes first with its servers, the usual as numbers")
    func theUnusualComesFirst() async throws {
        let s = service([
            row("/usr/bin/curl", .notable, usual: 0.1, updates: [1_800_000_000]), row("/fresh", .newProgram),
            row("/same", .updated, servers: 0, updates: [1_800_000_000]),
            row("/browser", .routine, usual: 12, servers: 14)
        ])
        let run = await invoke(["new-activity"], service: s)
        #expect(run.status == 0, "\(run.err)")
        let order = [
            "/usr/bin/curl: 1 new server, usually 0.1 a day, updated ", "/fresh: 1 new server", "/same: updated ",
            "/browser: 14 new servers, usually 12.0 a day"
        ]
        let places = try order.map { try #require(run.out.range(of: $0), "\(run.out)").lowerBound }
        #expect(places == places.sorted())
        #expect(run.out.components(separatedBy: "new.example").count == 3, "the browser's servers are not listed: \(run.out)")
        #expect(run.out.contains("(1 allowed, 1 denied)") && run.out.contains("new to every program"))
        #expect(!run.out.contains("history"))
        let all = await invoke(["new-activity", "-v"], service: s)
        #expect(all.out.contains("and 13 more"), "\(all.out)")
    }

    @Test("the time, the program and the update reach the service")
    func theQuery() async {
        let s = service([])
        #expect(await invoke(["new-activity"], service: s).out.contains("Nothing new."))
        _ = await invoke(["new-activity", "-l", "7d", "-a", "/Applications/Example.app", "-j"], service: s)
        _ = await invoke(["new-activity", "-u", "-a", "/Applications/Example.app"], service: s)
        #expect(s.newActivityQueries.map(\.windowSeconds) == [86_400, 604_800, 86_400])
        #expect(s.newActivityQueries.map(\.sinceUpdate) == [nil, nil, true])
        #expect(s.newActivityQueries.map { $0.process != nil } == [false, true, true])
    }

    @Test("a short or switched-off history is said")
    func aShortHistoryIsSaid() async {
        let run = await invoke(["new-activity"], service: service([], recording: false, start: 1_799_990_000))
        #expect(run.out.contains("switched off") && run.out.contains("not known yet"), "\(run.out)")
    }

    @Test(
        "a wrong call asks nothing",
        arguments: [["-l", "0h"], ["-l", "91d"], ["-l", "week"], ["-l", "9223372036854775807d"], ["-u"], ["-u", "-a", "/x", "-l", "1d"]])
    func aWrongCall(arguments: [String]) async {
        let s = service([])
        #expect(await invoke(["new-activity"] + arguments, service: s).status == 2)
        #expect(s.newActivityQueries.isEmpty)
    }
}
