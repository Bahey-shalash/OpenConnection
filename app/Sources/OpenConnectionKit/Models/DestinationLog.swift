import Clocks
import FileSystemPort
import Foundation
import Observation

/// Everywhere a program has connected to, one row per program and server, kept as a plain CSV file you can open in any
/// spreadsheet (`destinations.csv`). Rows come from the monitor's connection statistics: each connection is counted once,
/// and its bytes are added as they grow. A small state file next to the CSV remembers which connections were counted, so a
/// relaunch does not count them again.
public struct DestinationRecord: Identifiable, Equatable, Sendable {
    public var id: String { key }
    /// `processPath` + server, lowercased server.
    public let key: String
    public var processPath: String
    /// Host name when known, otherwise the address.
    public var destination: String
    public var addresses: [String] = []
    public var ports: [UInt16] = []
    public var firstSeen: Date
    public var lastSeen: Date
    public var connections = 0
    public var denied = 0
    public var bytesSent: UInt64 = 0
    public var bytesReceived: UInt64 = 0
    public var lastOutcome: MonitorOutcome = .unknown
    public var country: String?
    public var city: String?
    public var lastRuleID: String?
    public var processName: String { (processPath as NSString).lastPathComponent }

    static func key(process: String, destination: String) -> String { process + "\u{1f}" + destination.lowercased() }
}

@MainActor @Observable public final class DestinationLog {
    public private(set) var records: [DestinationRecord] = []
    /// The programs of the records, each once, the one seen last first.
    var programs: [String] {
        var seen = Set<String>()
        return records.sorted { $0.lastSeen > $1.lastSeen }.map(\.processPath).filter { seen.insert($0).inserted }
    }
    public private(set) var lastError: String?
    public private(set) var lastSaved: Date?
    /// nil keeps the log in memory only (tests, previews).
    public let fileURL: URL?
    private var byKey: [String: Int] = [:]
    /// Connection id → what was already added for it. Bounded: the oldest half is dropped past `maximumTracked`.
    private var counted: [String: Counted] = [:]
    private var countedOrder: [String] = []
    private let maximumTracked = 50_000
    /// Rows kept, so the file and the memory have an end (about 5 MB). Past it the rows seen longest ago go, a tenth at a time.
    public static let defaultMaximumRecords = 20_000
    private let maximumRecords: Int
    private var dirty = false
    /// The CSV exists but could not be read and could not be moved aside: nothing is written over it.
    private var savingBlocked = false
    /// Set while loading found an unreadable CSV. `saveIfNeeded` keeps showing it after later saves succeed.
    private var loadProblem: String?
    private let clock: any WallClock
    private let fileSystem: any FileSystem

    struct Counted: Codable, Equatable {
        var key: String
        var sent: UInt64
        var received: UInt64
    }
    private struct State: Codable {
        var counted: [String: Counted]
        var order: [String]
    }

    /// Default location: `~/Library/Application Support/OpenConnection/destinations.csv` (not synced, readable by you only).
    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("OpenConnection", isDirectory: true).appendingPathComponent("destinations.csv")
    }
    private var stateURL: URL? { fileURL?.deletingPathExtension().appendingPathExtension("state.json") }

    public init(
        fileURL: URL?, clock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem(), maximumRecords: Int = defaultMaximumRecords
    ) {
        self.fileURL = fileURL
        self.maximumRecords = maximumRecords
        self.clock = clock
        self.fileSystem = fileSystem
        load()
    }

    // MARK: merging

    /// Adds what is new in these connections. Call with every monitor refresh; repeats are free.
    public func merge(_ connections: [MonitorConnection]) {
        for c in connections {
            let server = c.host ?? c.remoteAddress
            guard !server.isEmpty, server != "unknown" else { continue }
            let key = DestinationRecord.key(process: c.processPath, destination: server)
            let index: Int
            if let i = byKey[key] {
                index = i
            } else {
                records.append(DestinationRecord(key: key, processPath: c.processPath, destination: server, firstSeen: c.firstSeen, lastSeen: c.lastSeen))
                index = records.count - 1
                byKey[key] = index
            }
            var r = records[index]
            let before = counted[c.id]
            if before == nil {
                r.connections += 1
                if c.outcome == .denied { r.denied += 1 }
                track(c.id, Counted(key: key, sent: c.sent, received: c.received))
                r.bytesSent += c.sent
                r.bytesReceived += c.received
            } else if let before {
                // Byte counters only grow; a smaller value (a reset) adds nothing.
                r.bytesSent += c.sent > before.sent ? c.sent - before.sent : 0
                r.bytesReceived += c.received > before.received ? c.received - before.received : 0
                counted[c.id] = Counted(key: key, sent: max(c.sent, before.sent), received: max(c.received, before.received))
            }
            if c.remoteAddress != server, !c.remoteAddress.isEmpty, !r.addresses.contains(c.remoteAddress), r.addresses.count < 16 {
                r.addresses.append(c.remoteAddress)
            }
            if let port = c.remotePort, !r.ports.contains(port), r.ports.count < 16 {
                r.ports.append(port)
                r.ports.sort()
            }
            r.firstSeen = min(r.firstSeen, c.firstSeen)
            if c.lastSeen >= r.lastSeen {
                r.lastSeen = c.lastSeen
                r.lastOutcome = c.outcome
                if c.ruleID != nil { r.lastRuleID = c.ruleID }
            }
            if let place = c.location, place.kind == .located {
                r.country = place.countryCode ?? r.country
                r.city = place.city ?? r.city
            } else if c.location?.kind == .localNetwork {
                r.country = "local"
            }
            if r != records[index] {
                records[index] = r
                dirty = true
            }
        }
        dropOldest()
    }
    private func dropOldest() {
        guard records.count > maximumRecords else { return }
        records = Array(records.sorted { $0.lastSeen > $1.lastSeen }.prefix(maximumRecords - maximumRecords / 10))
        byKey = Dictionary(records.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
        dirty = true
    }
    private func track(_ id: String, _ value: Counted) {
        counted[id] = value
        countedOrder.append(id)
        if countedOrder.count > maximumTracked {
            let drop = countedOrder.prefix(maximumTracked / 2)
            for old in drop { counted.removeValue(forKey: old) }
            countedOrder.removeFirst(drop.count)
        }
    }

    /// Writes the CSV and the state file when something changed. Atomic: a crash never leaves half a file.
    public func saveIfNeeded() {
        guard dirty, !savingBlocked, let fileURL, let stateURL else { return }
        do {
            try fileSystem.createDirectory(fileURL.deletingLastPathComponent(), mode: 0o700)
            try fileSystem.replace(fileURL, with: Data(Self.csv(records).utf8), mode: 0o600, durable: false)
            try fileSystem.replace(stateURL, with: JSONEncoder().encode(State(counted: counted, order: countedOrder)), mode: 0o600, durable: false)
            dirty = false
            lastSaved = clock.now()
            lastError = loadProblem
        } catch { lastError = tr("%@ could not be saved. %@", fileURL.lastPathComponent, errorText(error)) }
    }
    /// Forgets every row and deletes nothing else. The next save writes an empty file.
    public func clear() {
        records = []
        byKey = [:]
        counted = [:]
        countedOrder = []
        dirty = true
    }

    // MARK: file format

    public static let header = [
        "process", "process_path", "destination", "addresses", "ports", "first_seen", "last_seen",
        "connections", "denied", "bytes_sent", "bytes_received", "last_verdict", "country", "city", "rule_id"
    ]
    private static let dates: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func csv(_ records: [DestinationRecord]) -> String {
        var lines = [header.joined(separator: ",")]
        for r in records.sorted(by: { ($0.processName.lowercased(), $0.destination) < ($1.processName.lowercased(), $1.destination) }) {
            let fields = [
                r.processName, r.processPath, r.destination, r.addresses.joined(separator: " "), r.ports.map(String.init).joined(separator: " "),
                dates.string(from: r.firstSeen), dates.string(from: r.lastSeen), String(r.connections), String(r.denied),
                String(r.bytesSent), String(r.bytesReceived), r.lastOutcome.rawValue, r.country ?? "", r.city ?? "", r.lastRuleID ?? ""
            ]
            lines.append(fields.map(quote).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
    /// RFC 4180 quoting; a leading =, +, - or @ gets a ' so a spreadsheet does not run it as a formula.
    static func quote(_ field: String) -> String {
        var value = field
        if let first = value.first, "=+-@".contains(first) { value = "'" + value }
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    /// Like `parse`, but nil when the text is not a destination file at all (no header row, or a different one).
    static func parseStrict(_ text: String) -> [DestinationRecord]? {
        // Some spreadsheets put a byte order mark in front.
        let rows = splitRows(text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text)
        guard let first = rows.first, first == header else { return nil }
        return rows.dropFirst().compactMap { f in
            guard f.count == header.count, let firstSeen = dates.date(from: f[5]), let lastSeen = dates.date(from: f[6]) else { return nil }
            let path = f[1]
            let server = f[2]
            var r = DestinationRecord(
                key: DestinationRecord.key(process: path, destination: server), processPath: path, destination: server, firstSeen: firstSeen, lastSeen: lastSeen
            )
            r.addresses = f[3].split(separator: " ").map(String.init)
            r.ports = f[4].split(separator: " ").compactMap { UInt16($0) }
            r.connections = Int(amount(f[7]))
            r.denied = Int(amount(f[8]))
            r.bytesSent = amount(f[9])
            r.bytesReceived = amount(f[10])
            r.lastOutcome = MonitorOutcome(rawValue: f[11]) ?? .unknown
            r.country = f[12].isEmpty ? nil : f[12]
            r.city = f[13].isEmpty ? nil : f[13]
            r.lastRuleID = f[14].isEmpty ? nil : f[14]
            return r
        }
    }
    /// The largest amount taken from the file (281 TB). Anybody can edit the file, and the sum of all rows still has to fit into 64 bits.
    static let largestAmount: UInt64 = 1 << 48
    private static func amount(_ text: String) -> UInt64 { min(UInt64(text) ?? 0, largestAmount) }
    /// Spreadsheets end lines with CR LF, which Swift reads as one character.
    private static func endsLine(_ character: Character) -> Bool { character == "\n" || character == "\r\n" }
    private static func splitRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = Array(text).makeIterator()
        while let ch = chars.next() {
            if quoted {
                if ch == "\"" {
                    if let next = chars.next() {
                        if next == "\"" {
                            field.append("\"")
                        } else {
                            quoted = false
                            if next == "," {
                                row.append(field)
                                field = ""
                            } else if endsLine(next) {
                                row.append(field)
                                rows.append(row)
                                row = []
                                field = ""
                            } else if next != "\r" {
                                field.append(next)
                            }
                        }
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(ch)
                }
            } else if ch == "\"" && field.isEmpty {
                quoted = true
            } else if ch == "," {
                row.append(field)
                field = ""
            } else if endsLine(ch) {
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else if ch != "\r" {
                field.append(ch)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        // Undo the formula guard added by `quote`.
        return rows.map { $0.map { $0.hasPrefix("'") && $0.dropFirst().first.map { "=+-@".contains($0) } == true ? String($0.dropFirst()) : $0 } }
    }

    private func load() {
        guard let fileURL, let stateURL else { return }
        // A missing file is a first run. A file that exists but cannot be read is kept, never replaced by an empty log.
        if fileSystem.exists(fileURL) {
            do {
                guard let text = String(data: try fileSystem.read(fileURL), encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                if let parsed = Self.parseStrict(text) {
                    records = parsed
                    byKey = Dictionary(records.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { first, _ in first })
                } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: tr("it does not start with the expected header row")])
                }
            } catch { keepUnreadable(fileURL, error) }
        }
        guard fileSystem.exists(stateURL) else { return }
        do {
            let state = try JSONDecoder().decode(State.self, from: try fileSystem.read(stateURL))
            counted = state.counted
            countedOrder = state.order.filter { state.counted[$0] != nil }
        } catch { reportUnreadableState(stateURL, error) }
    }
    /// The state file only says what was already added for each connection. Without it those still in the history are added once more, so the
    /// places are kept and saved as usual, the amounts may be too high, and the person is told.
    private func reportUnreadableState(_ url: URL, _ error: any Error) {
        guard loadProblem == nil else { return }
        let name = url.lastPathComponent
        do {
            let kept = try UnreadableFile.setAside(url, at: clock.now(), fileSystem: fileSystem)
            loadProblem =
                tr(
                    "%@ could not be read, so data of recent connections may be counted twice. The old file was kept as %@. (%@)", name,
                    kept.lastPathComponent, errorText(error))
        } catch { loadProblem = tr("%@ could not be read, so data of recent connections may be counted twice. (%@)", name, errorText(error)) }
        lastError = loadProblem
    }
    private func keepUnreadable(_ url: URL, _ error: any Error) {
        let name = url.lastPathComponent
        do {
            let kept = try UnreadableFile.setAside(url, at: clock.now(), fileSystem: fileSystem)
            loadProblem =
                tr(
                    "%@ could not be read, so the list of places starts empty. The old file was kept as %@. (%@)", name, kept.lastPathComponent,
                    errorText(error))
        } catch {
            savingBlocked = true
            loadProblem =
                tr(
                    "%@ could not be read or moved aside. Places are not saved, so that the file is not overwritten. (%@)", name,
                    errorText(error))
        }
        lastError = loadProblem
    }
}
