import Foundation
import Testing

/// A difference between the answers recorded from the two history stores (`Golden/HistoryParity/`, plan step 1) and the one store's
/// answers, named after history-store-design.md, section 6. A delta changes the recorded replies at named places, and checks both the
/// recorded value it replaces and the value the one store gives; whatever no delta names must stay as recorded.
struct ParityDelta {
    /// A place in a reply: object keys and array indices, from the reply's root.
    typealias Path = [Any]
    enum Change {
        /// The recorded value at `path` and what replaces it.
        case replace(Path, recorded: Any, now: Any)
        /// Items the one store lists in the array at `path` that the recording lacks, at their indices in the new array.
        case insert(Path, items: [(index: Int, item: Any)])
        /// Keys that every object of the array at `path` has now and none had in the recording.
        case extend(Path, with: [String: Any])
    }

    let name: String
    let users: Set<UInt32>
    let changes: [Change]

    /// Applies the delta to `expected` (a copy of the recorded replies) after checking each change against the recording and against
    /// the one store's `produced` replies.
    func apply(to expected: inout Any, produced: Any, user: UInt32, sourceLocation: SourceLocation = #_sourceLocation) {
        guard users.contains(user) else { return }
        for change in changes {
            switch change {
            case .replace(let path, let recorded, let now):
                let place = path.map { "\($0)" }.joined(separator: " / ")
                #expect(Self.same(Self.value(at: path, in: expected), recorded), "\(name): recorded \(place)", sourceLocation: sourceLocation)
                #expect(Self.same(Self.value(at: path, in: produced), now), "\(name): now \(place)", sourceLocation: sourceLocation)
                Self.set(now, at: path, in: &expected)
            case .insert(let path, let items):
                var list = Self.value(at: path, in: expected) as? [Any] ?? []
                for (index, item) in items.sorted(by: { $0.index < $1.index }) { list.insert(item, at: min(index, list.count)) }
                let place = path.map { "\($0)" }.joined(separator: " / ")
                #expect(Self.same(Self.value(at: path, in: produced), list), "\(name): now \(place)", sourceLocation: sourceLocation)
                Self.set(list, at: path, in: &expected)
            case .extend(let path, let added):
                let rows = Self.value(at: path, in: expected) as? [[String: Any]] ?? []
                #expect(rows.allSatisfy { Set($0.keys).isDisjoint(with: added.keys) }, "\(name): recorded", sourceLocation: sourceLocation)
                Self.set(rows.map { $0.merging(added) { $1 } }, at: path, in: &expected)
            }
        }
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return (a as AnyObject).isEqual(b)
    }

    static func value(at path: Path, in root: Any) -> Any? {
        var current: Any? = root
        for step in path {
            if let key = step as? String {
                current = (current as? [String: Any])?[key]
            } else if let index = step as? Int {
                guard let array = current as? [Any], array.indices.contains(index) else { return nil }
                current = array[index]
            }
        }
        return current
    }

    static func set(_ value: Any, at path: Path, in root: inout Any) {
        guard let step = path.first else { return root = value }
        var child: Any = Self.value(at: [step], in: root) ?? NSNull()
        set(value, at: Array(path.dropFirst()), in: &child)
        if let key = step as? String, var object = root as? [String: Any] {
            object[key] = child
            root = object
        } else if let index = step as? Int, var array = root as? [Any] {
            array[index] = child
            root = array
        }
    }

    /// The JSON value of `text`.
    static func json(_ text: String) -> Any { (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) ?? NSNull() }
}

/// The deltas of checkpoint C, the second day, and the one that holds everywhere. Checkpoints A and B have one other, about
/// how often the files are written: over the first day both stores agree on every answer.
enum HistoryParityDeltas {
    /// The rows of `trafficConnections` say since 30 December 2026 how the connection went; the scenario's all went out over TCP.
    static var rowsSayHowTheyWent: ParityDelta {
        let added = ["direction": "outgoing", "transport": "tcp"]
        return ParityDelta(
            name: "connection rows carry direction and transport", users: [501, 502],
            changes: [.extend(["connections"], with: added), .extend(["connections.active"], with: added)])
    }

    static var dayTwo: [ParityDelta] {
        [reportsAccepted, flowElevenCounts, promptReportCounts, watermark, closedRowsListed, droppedRowsListed, opensCounted, generation]
    }

    /// K31 closed (section 6, 1): the history store refused two reports, flow 11's at its capacity and the prompt's second because it
    /// had retired the flow. There is no second store to fail, so both are accepted.
    static var reportsAccepted: ParityDelta {
        ParityDelta(
            name: "K31: reports the history store refused are accepted", users: [501, 502],
            changes: [
                .replace(["scenario", "day2.11.report1"], recorded: "refused capacityExceeded", now: "accepted"),
                .replace(["scenario", "prompt.report2"], recorded: "refused staleObservation", now: "accepted")
            ])
    }

    /// K31 closed (section 6, 1): the refusal at the history store's capacity also skipped the statistics, so flow 11's bytes (110 in,
    /// 11 out) were never counted. Now they count wherever its row counts: the row, the top lists, the series and the totals.
    static var flowElevenCounts: ParityDelta {
        var changes: [ParityDelta.Change] = []
        func add(_ path: ParityDelta.Path, bytesIn: Int, bytesOut: Int, keys: (String, String) = ("bytesIn", "bytesOut")) {
            changes.append(.replace(path + [keys.0], recorded: bytesIn, now: bytesIn + 110))
            changes.append(.replace(path + [keys.1], recorded: bytesOut, now: bytesOut + 11))
        }
        add(["connections", 0], bytesIn: 0, bytesOut: 0)
        add(["connections.active", 0], bytesIn: 0, bytesOut: 0)
        for dimension in ["process", "host", "domain", "rule"] {
            add(["top.\(dimension).86400", 0, "totals"], bytesIn: 340, bytesOut: 34)
            // The process list also holds the idle flow (5 and 5), which the other lists give its own server and rule.
            for window in ["259200", "all", "all.connections"] {
                add(["top.\(dimension).\(window)", 0, "totals"], bytesIn: dimension == "process" ? 345 : 340, bytesOut: dimension == "process" ? 39 : 34)
            }
        }
        add(["series.all.1d", 4, "totals"], bytesIn: 0, bytesOut: 0)
        add(["series.all.3d", 1, "totals"], bytesIn: 340, bytesOut: 34)
        add(["overview", "all"], bytesIn: 345, bytesOut: 39)
        add(["history", "totalTraffic"], bytesIn: 345, bytesOut: 39, keys: ("received", "sent"))
        changes.append(.insert(["history", "timeline"], items: [(4, bucket("2027-01-16T09:04:00Z", received: 110, sent: 11))]))
        return ParityDelta(name: "K31: flow 11's report feeds the statistics", users: [502], changes: changes)
    }

    /// Section 6, 4 and 6: the prompt flow's second report (400 in, 30 out) counts, and the legacy hide that followed reached the one
    /// store's row of the flow, which the history store had retired: its whole traffic (900 in, 80 out) is hidden, and it is the third
    /// hidden connection.
    static var promptReportCounts: ParityDelta {
        ParityDelta(
            name: "Behaviour changes 4 and 6: the prompt's second report counts and its hide reaches the one store", users: [501],
            changes: [
                .replace(["history", "totalTraffic", "received"], recorded: 7_220, now: 7_620),
                .replace(["history", "totalTraffic", "sent"], recorded: 530, now: 560),
                .replace(["history", "hiddenTraffic", "received"], recorded: 6_020, now: 6_920),
                .replace(["history", "hiddenTraffic", "sent"], recorded: 410, now: 490),
                .replace(["history", "hiddenConnections"], recorded: 2, now: 3),
                .insert(["history", "timeline"], items: [(0, bucket("2027-01-16T09:05:00Z", received: 400, sent: 30))]),
                .insert(["history", "hiddenTimeline"], items: [(0, bucket("2027-01-16T09:05:00Z", received: 400, sent: 30))]),
                .replace(["overview", "all", "bytesIn"], recorded: 7_220, now: 7_620),
                .replace(["overview", "all", "bytesOut"], recorded: 530, now: 560),
                .replace(["overview", "hidden", "bytesIn"], recorded: 6_520, now: 6_920),
                .replace(["overview", "hidden", "bytesOut"], recorded: 460, now: 490),
                .insert(["series.all.1d"], items: [(0, promptPoint(1_800_090_300))]),
                .insert(["series.hidden.1d"], items: [(0, promptPoint(1_800_090_300))]),
                .insert(["series.all.3d"], items: [(1, promptPoint(1_800_090_000))]),
                .insert(["series.hidden.3d"], items: [(1, promptPoint(1_800_090_000))])
            ])
    }

    /// The prompt's second report is now the latest event, which moves the store's watermark for both users.
    static var watermark: ParityDelta {
        ParityDelta(
            name: "Behaviour change 4: the latest event is the prompt's accepted report", users: [501, 502],
            changes: [.replace(["overview", "watermark"], recorded: 1_800_090_240, now: 1_800_090_300)])
    }

    /// Section 6, 4: the `history` reply lists closed rows for 3 days (was 1): user 501's flow reported after the clock stepped back.
    static var closedRowsListed: ParityDelta {
        ParityDelta(
            name: "Behaviour change 4: closed rows are listed for 3 days", users: [501],
            changes: [
                .insert(
                    ["history", "connections"],
                    items: [
                        (
                            0,
                            record(
                                6, user: 501, program: alpha, address: "192.0.2.10", rule: "allow-web", verdict: "allowed", started: "2027-01-15T08:00:30Z",
                                reported: "2027-01-15T08:00:35Z", closed: true, received: 700, sent: 70)
                        )
                    ])
            ])
    }

    /// Section 6, 4: user 502 also sees the rows the history store dropped: the closed denied flow (a day and a half old), the idle open
    /// flow it retired at its capacity edge, and flow 11, which it refused there. The four recorded rows are unchanged.
    static var droppedRowsListed: ParityDelta {
        ParityDelta(
            name: "Behaviour change 4: the flows the history store dropped are listed", users: [502],
            changes: [
                .insert(
                    ["history", "connections"],
                    items: [
                        (
                            0,
                            record(
                                2, user: 502, program: beta, address: "192.0.2.66", rule: "deny-ads", verdict: "denied", started: "2027-01-15T08:00:10Z",
                                reported: "2027-01-15T08:00:10Z", closed: true, received: 0, sent: 0)
                        ),
                        (
                            1,
                            record(
                                5, user: 502, program: beta, address: "192.0.2.11", rule: "allow-api", verdict: "allowed", started: "2027-01-15T08:00:40Z",
                                reported: "2027-01-15T08:00:40Z", closed: false, received: 5, sent: 5)
                        ),
                        (
                            6,
                            record(
                                11, user: 502, program: beta, address: "192.0.2.10", rule: "allow-web", verdict: "allowed", started: "2027-01-16T09:04:00Z",
                                reported: "2027-01-16T09:04:00Z", closed: false, received: 110, sent: 11,
                                timeline: [bucket("2027-01-16T09:04:00Z", received: 110, sent: 11)])
                        )
                    ])
            ])
    }

    /// Section 6, 4: `connectionsOpened` counts the decided connections; the history store counted those it admitted, and it refused
    /// flow 11.
    static var opensCounted: ParityDelta {
        ParityDelta(
            name: "Behaviour change 4: connectionsOpened counts decided connections", users: [502],
            changes: [.replace(["history", "connectionsOpened"], recorded: 6, now: 7)])
    }

    /// The store's generation counts journal records and compactions: the two accepted reports are two more records, and one rewrite
    /// is gone since the first day (`hiddenInOneRewrite`).
    static var generation: ParityDelta {
        ParityDelta(
            name: "status.generation: the two accepted reports are two more journal records, less one rewrite", users: [501, 502],
            changes: [.replace(["status", "generation"], recorded: 26, now: 27)])
    }

    /// Hiding connections used to rewrite the files twice when a rule had hidden another just before (R-31): once for each.
    static func hiddenInOneRewrite(recorded: Int) -> ParityDelta {
        ParityDelta(
            name: "status.generation: a hide is one rewrite", users: [501, 502],
            changes: [.replace(["status", "generation"], recorded: recorded, now: recorded - 1)])
    }

    // MARK: values

    private static let alpha = (path: "/Applications/Alpha.app/Contents/MacOS/Alpha", instance: "audit-token:9QEAAPUBAAAUAAAA9QEAABQAAAAdJQAAoIYBAAEAAAA=")
    private static let beta = (path: "/usr/local/bin/beta", instance: "audit-token:9gEAAPYBAAAUAAAA9gEAABQAAAAeJQAAoIYBAAEAAAA=")

    private static func bucket(_ start: String, received: Int, sent: Int) -> Any {
        ["start": start, "tierID": "day", "traffic": ["received": received, "sent": sent]]
    }

    private static func promptPoint(_ start: Int) -> Any {
        ["start": start, "totals": ["allowed": 0, "bytesIn": 400, "bytesOut": 30, "connections": 0, "denied": 0]]
    }

    /// A `history` record of a scenario flow reported once on port 443 over TCP.
    private static func record(
        _ flow: Int, user: Int, program: (path: String, instance: String), address: String, rule: String, verdict: String, started: String,
        reported: String, closed: Bool, received: Int, sent: Int, timeline: [Any] = []
    ) -> Any {
        let descriptor: [String: Any] = [
            "direction": "outgoing", "executablePath": program.path, "flowID": String(format: "00000000-0000-4000-8000-%012d", flow),
            "historicalRuleID": rule, "historicalVerdict": verdict, "processInstanceID": program.instance, "remoteAddress": address, "remotePort": 443,
            "startedAt": started, "transport": "tcp", "userID": user, "verifiedHostnames": [Any]()
        ]
        let latest: [String: Any] = ["closed": closed, "cumulative": ["received": received, "sent": sent], "observedAt": reported, "sequence": 1]
        return ["descriptor": descriptor, "latest": latest, "timeline": timeline]
    }
}
