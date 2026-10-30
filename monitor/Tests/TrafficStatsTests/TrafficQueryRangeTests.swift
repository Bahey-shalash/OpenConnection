import CryptoKit
import XCTest

@testable import TrafficStats

/// Today's top, series and row answers for every window up to 3 days, pinned before the tiers past 3 days are added
/// (history-store-design.md, plan step 1). A seeded 4-day stream of two users is queried mid-stream and at its end; the rendered
/// answers are the committed `Golden/TrafficQueryRange/answers.txt`.
final class TrafficQueryRangeTests: XCTestCase {
    static let topic = "TrafficQueryRange"
    static let fileName = "answers.txt"
    static let t0: Int64 = 1_800_000_000
    static let day: Int64 = 86_400

    /// The windows a query may use today, at most 3 days.
    static let windows: [Int64] = [1, 60, 300, 3_600, 6 * 3_600, day, 2 * day, 3 * day - 1, 3 * day]
    /// Series spans with the step the app uses for each, at most 3 days.
    static let spans: [(span: Int64, step: Int64)] = [(300, 1), (3_600, 10), (6 * 3_600, 60), (day, 60), (3 * day, 600), (3 * day, 3_600)]

    func testAnswersWithinThreeDaysMatchTheRecording() throws {
        let rendered = Data(try Self.answers(configuration: HistoryConfiguration()).utf8)
        try GoldenFile.record(rendered, Self.topic, Self.fileName)
        XCTAssertEqual(String(decoding: rendered, as: UTF8.self), String(decoding: try GoldenFile.read(Self.topic, Self.fileName), as: UTF8.self))
    }

    /// The seeded stream: a connection every 37 s for 4 days, with one to three data events and usually a close a minute later.
    static func stream() -> [TrafficEvent] {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> UInt64 {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            return seed
        }
        var events: [TrafficEvent] = []
        var n = 0
        for offset in stride(from: Int64(0), to: 4 * day, by: 37) {
            let at = t0 + offset
            let r = next()
            let id = "c\(n)"
            let user: UInt32 = r % 3 == 0 ? 501 : 0
            let suffix = r % 5 == 0 ? "co.uk" : "example.org"
            let rule = r % 7 == 0 ? nil : "r\(r % 5)"
            events.append(
                .open(
                    at: at, connectionID: id, codeIdentity: "/Applications/P\(r % 13).app", host: "h\((r >> 8) % 41).\(suffix)",
                    remoteAddress: "198.51.100.\((r >> 16) % 250)", remotePort: 443, ruleID: rule, outcome: r % 11 == 0 ? .denied : .allowed,
                    userID: user))
            for k in 0..<Int64(1 + (r >> 20) % 3) {
                events.append(.data(at: at + k * 17, connectionID: id, bytesIn: (r >> 24) % 5_000, bytesOut: (r >> 36) % 700, userID: user))
            }
            if r % 9 != 0 { events.append(.close(at: at + 60, connectionID: id, userID: user)) }
            n += 1
        }
        // Ordered by time, and in the order written within one second.
        return events.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }

    /// Feeds the stream into a history with `configuration` and renders every answer at two moments.
    static func answers(configuration: HistoryConfiguration) throws -> String {
        var history = try TrafficHistory(configuration: configuration, salt: Array(repeating: 3, count: 16))
        var out = ""
        var rendered = Set<Int64>()
        for event in stream() {
            for moment in [t0 + 2 * day + day / 2, t0 + 4 * day - 1] where event.at > moment && !rendered.contains(moment) {
                history.apply(.advance(to: moment))
                out += render(history, at: moment)
                rendered.insert(moment)
            }
            history.apply(.event(event))
        }
        history.apply(.advance(to: t0 + 4 * day + 60))
        out += render(history, at: t0 + 4 * day + 60)
        return out
    }

    static func text(_ c: Counters) -> String { "\(c.bytesIn)/\(c.bytesOut)/\(c.connections)/\(c.allowed)/\(c.denied)" }

    static func render(_ history: TrafficHistory, at now: Int64) -> String {
        var out = "== now \(now)\n"
        for scope in [UserScope.all, .user(0), .user(501)] {
            out += "-- scope \(scope)\n"
            for window in windows {
                out += "all \(window): \(text(history.counters(.all, windowSeconds: window, now: now, scope: scope)))\n"
                for kind in [CounterKind.process, .host, .domain, .rule] {
                    for metric in [RankMetric.totalBytes, .connections] {
                        let top = history.top(kind, windowSeconds: window, metric: metric, limit: 5, now: now, scope: scope)
                        out += "top \(kind) \(window) \(metric): " + top.map { "\($0.name)=\(text($0.counters))" }.joined(separator: " ") + "\n"
                    }
                }
            }
            for (span, step) in spans {
                for (kind, name) in [(CounterKind.all, ""), (.process, "/Applications/P3.app"), (.host, "h7.example.org")] {
                    let points = history.timeSeries(kind, name: name, from: now - span + 1, to: now, step: step, scope: scope)
                    let filled = points.filter { !$0.counters.isZero }.map { "\($0.start)=\(text($0.counters))" }.joined(separator: " ")
                    var sum = Counters()
                    for point in points { sum.add(point.counters) }
                    // Long series are pinned by their sum and a digest of every point, which keeps the file readable.
                    let digest = SHA256.hash(data: Data(filled.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
                    let body = span <= 3_600 ? filled : "sum \(text(sum)) digest \(digest)"
                    out += "series \(kind) \(span)/\(step): \(points.count) points; \(body)\n"
                }
            }
            var recent = ConnectionFilter()
            recent.seenSince = now - 3_600
            for (label, filter, sort) in [
                ("rows", ConnectionFilter(), ConnectionSort.lastSeenDescending), ("rows recent bytes", recent, .totalBytesDescending),
                ("rows first", ConnectionFilter(), .firstSeenAscending)
            ] {
                let rows = history.connections(matching: filter, sort: sort, limit: 20, scope: scope)
                let cells = rows.map { "\($0.userID):\($0.connectionID)@\($0.firstSeen)-\($0.closedAt ?? -1)=\($0.bytesIn)/\($0.bytesOut)" }
                out += "\(label): " + cells.joined(separator: " ") + "\n"
            }
        }
        return out
    }
}
