import Clocks
import FileSystemPort
import Foundation
import Observation
import PolicyWire

/// Everywhere a program has connected to, one row per program and server. The service keeps this list for good while `recordHistory` is on,
/// also while this app is closed. The app does not record anything itself: `refresh` reads the list from the service and keeps it in memory while
/// someone can see it (`AppGraph.needsDestinations`), and nothing is written to a file. `export` writes a CSV copy, and only when the person asks
/// for one.
public struct DestinationRecord: Identifiable, Equatable, Sendable {
    public var id: String { key }
    /// `processPath` + server, lowercased server.
    public let key: String
    public var processPath: String
    /// Host name when known, otherwise the address.
    public var destination: String
    public var addresses: [String] = []
    /// The service keeps no ports per place, so this is empty.
    public var ports: [UInt16] = []
    public var firstSeen: Date
    public var lastSeen: Date
    public var connections = 0
    public var denied = 0
    public var bytesSent: UInt64 = 0
    public var bytesReceived: UInt64 = 0
    /// `allowed` or `denied` when every connection had that verdict, `unknown` when they differ.
    public var lastOutcome: MonitorOutcome = .unknown
    public var country: String?
    public var city: String?
    public var lastRuleID: String?
    /// The account the service's row is of.
    var userID: UInt32?
    public var processName: String { (processPath as NSString).lastPathComponent }
    /// Something was let through and no byte of it is counted. macOS often reports no end, and so no amount, of a very short connection.
    var isAmountUnknown: Bool { bytesSent == 0 && bytesReceived == 0 && connections > denied }

    static func key(process: String, destination: String) -> String { process + "\u{1f}" + destination.lowercased() }
}

extension DestinationRecord {
    /// The service's row for one program and server.
    init(row: TrafficDestinationRow) {
        processPath = row.process
        destination = row.host
        key = Self.key(process: row.process, destination: row.host)
        firstSeen = Date(timeIntervalSince1970: TimeInterval(row.firstSeen))
        lastSeen = Date(timeIntervalSince1970: TimeInterval(row.lastSeen))
        addresses = row.remoteAddress.map { [$0] } ?? []
        connections = Int(clamping: row.connections)
        denied = Int(clamping: row.denied)
        bytesSent = row.bytesOut
        bytesReceived = row.bytesIn
        lastOutcome = row.denied == 0 ? .allowed : row.allowed == 0 ? .denied : .unknown
        if let place = row.location {
            if place.kind == .located {
                country = place.countryCode
                city = place.city
            } else if place.kind == .localNetwork {
                country = "local"
            }
        }
        lastRuleID = row.ruleID
        userID = row.userID
    }
    /// Takes in what another account did with the same program at the same place. What is said of the latest connection stays.
    mutating func add(_ other: DestinationRecord) {
        func sum<Count: FixedWidthInteger>(_ a: Count, _ b: Count) -> Count {
            let (sum, overflow) = a.addingReportingOverflow(b)
            return overflow ? .max : sum
        }
        addresses += other.addresses.filter { !addresses.contains($0) }
        firstSeen = min(firstSeen, other.firstSeen)
        lastSeen = max(lastSeen, other.lastSeen)
        connections = sum(connections, other.connections)
        denied = sum(denied, other.denied)
        bytesSent = sum(bytesSent, other.bytesSent)
        bytesReceived = sum(bytesReceived, other.bytesReceived)
        if lastOutcome != other.lastOutcome { lastOutcome = .unknown }
        if country == nil { (country, city) = (other.country, other.city) }
    }
}

@MainActor @Observable public final class DestinationLog {
    /// The rows last read from the service, the one seen last first.
    public private(set) var records: [DestinationRecord] = []
    /// What each account has of the places that several reached, as root and the person do, by key. The list adds them up.
    @ObservationIgnored private var shares: [String: [DestinationRecord]] = [:]
    /// Why the last read failed or a leftover file could not be removed, nil when neither happened.
    public private(set) var lastError: String?
    /// When the rows were last read, nil before the first read.
    public private(set) var lastRefreshed: Date?
    /// The service the rows come from. nil while there is no service.
    public var source: (@MainActor () -> (any TrafficSource)?)?
    /// No read came back yet, or the rows were let go since.
    private var isAway = true
    /// The rows are not here and can be read: a page stays blank for that moment and does not say that there is nothing.
    var isOnItsWay: Bool { isAway && source?() != nil }
    /// The rows read per refresh, newest first. The CSV file this app kept before had the same limit.
    public static let maximumRecords = 20_000
    /// The last whole read stopped at `maximumRecords`: the service keeps older places that are not here.
    public private(set) var isCut = false
    /// `refreshIfDue` reads again no sooner than this after the last read.
    public static let refreshInterval: TimeInterval = 60
    /// Rows `refreshNewest` reads. More places than this in ten seconds wait for the next whole read.
    static let newestCount = 200
    /// The CSV file the app wrote before the service kept the list, in the user's Library. Nothing writes it any more; erasing removes it.
    public static var leftoverURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("OpenConnection", isDirectory: true).appendingPathComponent("destinations.csv")
    }
    private let clock: any WallClock
    private let leftoverFile: URL?
    private let fileSystem: any FileSystem
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Counts `forget` and `release`: a read that began before one of them brings rows that nobody wants any more.
    @ObservationIgnored private var drops = 0

    public init(clock: any WallClock = SystemClock(), leftoverFile: URL? = nil, fileSystem: any FileSystem = LiveFileSystem()) {
        self.clock = clock
        self.leftoverFile = leftoverFile
        self.fileSystem = fileSystem
    }

    /// The programs of the records, each once, the one seen last first.
    var programs: [String] {
        var seen = Set<String>()
        return records.sorted { $0.lastSeen > $1.lastSeen }.map(\.processPath).filter { seen.insert($0).inserted }
    }

    // MARK: reading

    /// Reads the service's list, newest first, up to `maximumRecords`. Nothing is written anywhere. Keeps the rows it had when the read fails.
    /// Asked for while another read runs, it reads after that one, whose answer may be older than what the caller wants to see.
    public func refresh() async {
        while let running = reading { await running.value }
        guard let service = source?() else { return }
        let read = Task { await read(from: service) }
        reading = read
        await read.value
    }
    private func read(from service: any TrafficSource) async {
        defer { reading = nil }
        let wanted = drops
        do {
            var rows: [TrafficDestinationRow] = []
            while rows.count < Self.maximumRecords {
                let page = min(1000, Self.maximumRecords - rows.count)
                let next = try await service.destinations(TrafficDestinationsQuery(sort: .lastSeenDescending, limit: page, offset: rows.count))
                guard drops == wanted else { return }
                rows += next
                if next.count < page { break }
            }
            show(rows.map(DestinationRecord.init(row:)))
            isCut = rows.count >= Self.maximumRecords
            lastError = nil
        } catch {
            guard drops == wanted else { return }
            lastError = tr("The list of sites could not be read from the service. %@", errorText(error))
        }
        isAway = false
        lastRefreshed = clock.now()
    }

    /// Puts these rows in place of the ones shown, the newest first. Rows of one place from several accounts become one. A row that an account gave
    /// before is dropped. `refresh` uses it; tests set up rows with it.
    func show(_ rows: [DestinationRecord]) {
        var places: [DestinationRecord] = []
        var index: [String: Int] = [:]
        shares = [:]
        for row in rows {
            guard let place = index[row.key] else {
                index[row.key] = places.count
                places.append(row)
                continue
            }
            let known = shares[row.key] ?? [places[place]]
            guard !known.contains(where: { $0.userID == row.userID }) else { continue }
            shares[row.key] = known + [row]
            places[place].add(row)
        }
        records = places
        isAway = false
    }

    /// Reads the list unless it is here already, and waits for a read that runs. For who needs the rows now.
    func load() async {
        while let running = reading { await running.value }
        if lastRefreshed == nil { await refresh() }
    }

    /// `refresh`, unless the last read was less than `refreshInterval` ago.
    public func refreshIfDue() async {
        if reading != nil { return }
        if let lastRefreshed, abs(clock.now().timeIntervalSince(lastRefreshed)) < Self.refreshInterval { return }
        await refresh()
    }

    /// What happened since the last read, for a page that is on screen: only the places seen last are read and put in front. Whoever looks right
    /// after something was blocked finds it. Once the last whole read is a minute old, it reads everything.
    public func refreshNewest() async {
        if reading != nil { return }
        guard let lastRefreshed, abs(clock.now().timeIntervalSince(lastRefreshed)) < Self.refreshInterval, let service = source?() else {
            return await refreshIfDue()
        }
        let read = Task {
            defer { reading = nil }
            // A failure says nothing: the whole read that follows does.
            let newest = try? await service.destinations(TrafficDestinationsQuery(sort: .lastSeenDescending, limit: Self.newestCount, offset: 0))
            // The history was erased meanwhile.
            guard let newest, self.lastRefreshed != nil else { return }
            let known = records.flatMap { shares[$0.key] ?? [$0] }
            // The rows are newest first, so the ones that did not change stand near the front.
            let front = known.prefix(2 * Self.newestCount)
            let changed = newest.map(DestinationRecord.init(row:)).filter { !front.contains($0) }
            // An account's row takes the place of the one it gave before.
            if !changed.isEmpty { show(changed + known) }
        }
        reading = read
        await read.value
    }

    /// Forgets the rows in memory. The service's list is not touched: erase the history for that.
    public func forget() {
        drop()
        lastError = nil
        isAway = false
    }

    /// Lets go of the rows while nobody can see them: the longest list the app holds. The service has it, and it is read again when asked for.
    func release() {
        drop()
        isAway = true
    }
    private func drop() {
        drops += 1
        records = []
        shares = [:]
        isCut = false
        lastRefreshed = nil
    }

    /// Removes the CSV file and its state file that the app kept before the service kept the list. Nothing else is touched.
    public func removeLeftovers() {
        guard let leftoverFile else { return }
        let state = leftoverFile.deletingPathExtension().appendingPathExtension("state.json")
        for url in [leftoverFile, state] {
            do { try fileSystem.remove(url) } catch {
                lastError = tr("%@ could not be removed. %@", url.lastPathComponent, errorText(error))
            }
        }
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

    /// The CSV text of these rows, sorted by program name, then destination.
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
        // By code point: a line ending of two, or a comma with a combining mark after it, is one character that is none of these.
        guard value.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
    }
}
