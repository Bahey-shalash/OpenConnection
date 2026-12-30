import Foundation
import Testing

@testable import TrafficStats

/// What counts as new for a program, worked out from the destination table.
struct NewActivityTests {
    private let start: Int64 = 1_800_000_000
    private let day: Int64 = 86_400

    /// A history where each entry is one connection: days after the start, program, host, user.
    private func history(_ connections: [(day: Double, program: String, host: String, user: UInt32)], now: Double) throws -> TrafficHistory {
        var history = try TrafficHistory(configuration: .allTime)
        for (index, item) in connections.sorted(by: { $0.day < $1.day }).enumerated() {
            let at = start + Int64(item.day * Double(day))
            #expect(history.apply(.event(userOpen(at, "c\(index)", user: item.user, proc: item.program, host: item.host, rule: nil))) == nil)
        }
        history.apply(.advance(to: start + Int64(now * Double(day))))
        return history
    }
    private func activity(_ history: TrafficHistory, lastDays: Int64 = 1, program: String? = nil) -> [ProgramActivity] {
        history.newActivity(scope: .user(1), since: history.now - lastDays * day, program: program, suffixes: PublicSuffixList.bundled) { $0.hasPrefix("10.") }
            .programs
    }

    @Test("another host of a known site is not new; another site is, once, with its hosts counted")
    func sitesCount() throws {
        let h = try history(
            [
                (0, "/tool", "a.example.com", 1), (9.5, "/tool", "b.example.com", 1), (9.5, "/tool", "x.other.org", 1), (9.6, "/tool", "y.other.org", 1),
                (9.7, "/tool", "10.0.0.7", 1), (9.8, "/tool", "203.0.113.9", 1)
            ], now: 10)
        let found = try #require(activity(h).first)
        #expect(found.kind == .notable)
        #expect(found.servers.map(\.name) == ["203.0.113.9", "other.org"], "newest first, without the local address")
        #expect(found.servers.last?.hosts == 2)
        #expect(found.servers.last?.counters.connections == 2)
        #expect(found.servers.last?.firstSeen == start + Int64(9.5 * Double(day)))
        #expect(found.firstSeen == start)
    }

    @Test("a program is compared with its own past")
    func kinds() throws {
        var connections: [(day: Double, program: String, host: String, user: UInt32)] = []
        for number in 0..<60 { connections.append((Double(number) / 6, "/browser", "site\(number).com", 1)) }
        connections += [(0, "/quiet", "home.net", 1), (9.9, "/quiet", "elsewhere.net", 1), (9.5, "/fresh", "home.net", 1)]
        connections += [(8, "/young", "one.net", 1), (9.5, "/young", "two.net", 1), (0, "/same", "home.net", 1), (9.9, "/same", "home.net", 1)]
        let found = activity(try history(connections, now: 10))
        #expect(found.map(\.program) == ["/quiet", "/fresh", "/young", "/browser"], "notable first, routine last, unchanged ones absent")
        #expect(found.map(\.kind) == [.notable, .newProgram, .learning, .routine])
        #expect(found[0].usualPerDay == 0)
        #expect(abs(found[3].usualPerDay - 6) < 0.3, "\(found[3].usualPerDay)")
        #expect(activity(try history(connections, now: 10), program: "/fresh").map(\.program) == ["/fresh"])
    }

    @Test("many more new servers than usual are notable even for a program that often has some")
    func aBurstIsNotable() throws {
        var connections = (0..<20).map { (day: Double($0) / 2, program: "/app", host: "usual\($0).com", user: UInt32(1)) }
        connections += (0..<30).map { (day: 9.6, program: "/app", host: "burst\($0).com", user: UInt32(1)) }
        #expect(activity(try history(connections, now: 10)).first?.kind == .notable)
    }

    @Test("a server is new to the user only when no other program of the user knew it, whatever other users did")
    func newToTheUser() throws {
        let h = try history(
            [
                (0, "/a", "known.com", 1), (0, "/b", "home.com", 1), (9.5, "/b", "known.com", 1), (9.6, "/b", "unseen.com", 1), (1, "/c", "unseen.com", 2),
                (9.7, "/secret", "private.com", 2)
            ], now: 10)
        let found = activity(h)
        #expect(found.map(\.program) == ["/b"], "nothing of the other user")
        #expect(found.first?.servers.map(\.newToUser) == [true, false])
        #expect(h.newActivity(scope: .user(1), since: 0, suffixes: nil) { _ in false }.historyStart == start)
        #expect(h.newActivity(scope: .user(9), since: 0, suffixes: nil) { _ in false }.historyStart == nil)
    }

    @Test("the programs of several users are one list, and a server both reached is one server")
    func severalUsersAreOneList() throws {
        let h = try history(
            [
                (0, "/tool", "a.example.com", 1), (0, "/tool", "old.org", 0), (9.5, "/tool", "new.org", 1), (9.6, "/tool", "new.org", 0),
                (9.7, "/tool", "new.org", 2), (9.8, "/tool", "old.org", 1)
            ], now: 10)
        let found = h.newActivity(scope: .users([0, 1]), since: h.now - day, suffixes: PublicSuffixList.bundled) { _ in false }
        #expect(found.programs.count == 1)
        let servers = try #require(found.programs.first).servers
        #expect(servers.map(\.name) == ["new.org"], "old.org is not new to the program")
        #expect(servers.first?.hosts == 1)
        #expect(servers.first?.counters.connections == 2, "user 2 is not in it")
    }
}
