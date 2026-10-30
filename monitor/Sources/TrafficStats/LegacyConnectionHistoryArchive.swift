import CryptoKit
import Foundation

/// The archive of the retired connection history store (invariants.md D41, `history.enc`), read once so this store can import it
/// (history-store-design.md, section 4). Read only: nothing here writes the format. It goes one release after the import shipped.
///
/// The archive is a JSON envelope `{"format","revision","sealed","version"}` whose `sealed` field is the AES-256-GCM box of the
/// store's JSON state, authenticated with `format NUL version NUL revision`. Dates are milliseconds since 1970.
public struct LegacyConnectionHistoryArchive: Sendable, Equatable {
    /// An archive larger than this was never written.
    public static let maximumBytes = 128 * 1024 * 1024

    /// One reported flow the archive lists, with what this store needs to rebuild or complete its row.
    public struct Flow: Sendable, Equatable {
        public var userID: UInt32
        public var flowID: String
        public var executablePath: String
        public var remoteAddress: String
        public var remotePort: UInt16
        public var detail: ConnectionDetail
        /// What the filter reported doing: the archive's historical verdict.
        public var verdict: Outcome
        /// The rule, kept only when the service's decision agreed with the report.
        public var ruleID: String?
        public var latest: Observation?
        /// The flow's bytes by time, taken from its timeline at the finest resolution it still held, oldest first. Bytes older than the
        /// timeline (it kept a day) are placed at the flow's start, so the parts add up to `latest`.
        public var traffic: [Slice]
    }

    /// The flow's last accepted report.
    public struct Observation: Sendable, Equatable {
        public var sequence: UInt64
        /// Unix seconds.
        public var observedAt: Int64
        public var bytesIn: UInt64
        public var bytesOut: UInt64
        public var closed: Bool
    }

    /// Bytes received and sent at one time (Unix seconds).
    public struct Slice: Sendable, Equatable {
        public var at: Int64
        public var bytesIn: UInt64
        public var bytesOut: UInt64
    }

    /// Every visible flow, by user and then flow ID.
    public var flows: [Flow]
    /// The digests of the hidden flows (`hiddenDigest(flowID:userID:)`).
    public var hiddenDigests: Set<String>
    public var salt: Data
    public var revision: UInt64

    /// Opens and reads an archive. A wrong key or damaged bytes are `wrongKeyOrCorrupt`, another version `unsupportedVersion`, and
    /// anything the retired store could not have written `corrupt`.
    public init(archive data: Data, key: SymmetricKey) throws {
        guard key.bitCount == 256, data.count <= Self.maximumBytes else { throw TrafficStatsError.corrupt("legacy archive size") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let envelope = try? decoder.decode(Envelope.self, from: data), envelope.format == "OpenConnection.History" else {
            throw TrafficStatsError.corrupt("legacy archive envelope")
        }
        guard envelope.version == 1 else { throw TrafficStatsError.unsupportedVersion }
        let authenticated = Data("\(envelope.format)\0\(envelope.version)\0\(envelope.revision)".utf8)
        guard let box = try? AES.GCM.SealedBox(combined: envelope.sealed), let plain = try? AES.GCM.open(box, using: key, authenticating: authenticated)
        else { throw TrafficStatsError.wrongKeyOrCorrupt }
        guard let state = try? decoder.decode(State.self, from: plain), state.revision == envelope.revision, state.salt.count == 32 else {
            throw TrafficStatsError.corrupt("legacy archive state")
        }
        salt = state.salt
        revision = state.revision
        hiddenDigests = Set(state.hidden.keys)
        guard hiddenDigests.allSatisfy(Self.isDigest) else { throw TrafficStatsError.corrupt("legacy hidden digest") }
        flows = try state.visible.map { key, value in try Self.flow(value, key: key, tiers: state.limits.tiers) }
            .sorted { ($0.userID, $0.flowID) < ($1.userID, $1.flowID) }
    }

    /// The digest the retired store kept for a hidden flow: SHA-256 of the archive's salt and "uid|id", in lowercase hexadecimal.
    public func hiddenDigest(flowID: String, userID: UInt32) -> String {
        SHA256.hash(data: salt + Data("\(userID)|\(flowID)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func seconds(_ date: Date) throws -> Int64 {
        let value = date.timeIntervalSince1970
        guard value.isFinite, value >= 0, value <= Double(UserTrafficHistory.maxTime) else { throw TrafficStatsError.corrupt("legacy time") }
        return Int64(value)
    }

    private static func flow(_ visible: Visible, key: String, tiers: [Tier]) throws -> Flow {
        let d = visible.descriptor
        guard key == "\(d.userID)|\(d.flowID)", !d.flowID.isEmpty, !d.executablePath.isEmpty, d.verifiedHostnames.count <= ConnectionDetail.maxVerifiedHostnames
        else { throw TrafficStatsError.corrupt("legacy flow") }
        let started = try seconds(d.startedAt)
        let detail = ConnectionDetail(
            processInstanceID: d.processInstanceID, assertedHostname: d.assertedHostname, verifiedHostnames: d.verifiedHostnames,
            transport: ["tcp": .tcp, "udp": .udp, "icmp": .icmp][d.transport] ?? .other, direction: d.direction == "incoming" ? .incoming : .outgoing,
            startedAt: started)
        guard detail.isValid, UserTrafficHistory.fits(d.flowID), UserTrafficHistory.fits(d.executablePath), UserTrafficHistory.fits(d.remoteAddress),
            UserTrafficHistory.fits(d.historicalRuleID)
        else { throw TrafficStatsError.corrupt("legacy flow") }
        let latest = try visible.latest.map { o in
            Observation(
                sequence: o.sequence, observedAt: try seconds(o.observedAt), bytesIn: o.cumulative.received, bytesOut: o.cumulative.sent, closed: o.closed)
        }
        let verdict: Outcome = d.historicalVerdict == "allowed" ? .allowed : d.historicalVerdict == "denied" ? .denied : .unknown
        return Flow(
            userID: d.userID, flowID: d.flowID, executablePath: d.executablePath, remoteAddress: d.remoteAddress, remotePort: d.remotePort ?? 0,
            detail: detail, verdict: verdict, ruleID: d.historicalRuleID, latest: latest,
            traffic: try slices(visible.timeline.counters, tiers: tiers, latest: latest, startedAt: started))
    }

    /// The timeline added every report to every tier, so the finest tier's buckets are exact and each coarser bucket holds them plus
    /// what aged out of the finer tiers. Taking the finest buckets, then what each coarser bucket holds beyond the finer ones inside
    /// it, counts every byte once. What the coarsest tier no longer held goes to the start.
    private static func slices(_ counters: [String: Counter], tiers: [Tier], latest: Observation?, startedAt: Int64) throws -> [Slice] {
        var placed: [Int64: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
        for (interval, buckets) in try buckets(counters, tiers: tiers) {
            // What the finer tiers already placed, per bucket of this tier.
            var finer: [Int64: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
            for (at, part) in placed {
                let index = floorDiv(at, interval)
                finer[index] = ((finer[index]?.bytesIn ?? 0) &+ part.bytesIn, (finer[index]?.bytesOut ?? 0) &+ part.bytesOut)
            }
            for (index, counter) in buckets {
                let inside = finer[index] ?? (0, 0)
                let rest = (
                    counter.received > inside.bytesIn ? counter.received - inside.bytesIn : 0,
                    counter.sent > inside.bytesOut ? counter.sent - inside.bytesOut : 0
                )
                guard rest.0 > 0 || rest.1 > 0 else { continue }
                let at = max(index * interval, startedAt)
                placed[at] = ((placed[at]?.bytesIn ?? 0) &+ rest.0, (placed[at]?.bytesOut ?? 0) &+ rest.1)
            }
        }
        let sumIn = placed.values.reduce(UInt64(0)) { $0 &+ $1.bytesIn }
        let sumOut = placed.values.reduce(UInt64(0)) { $0 &+ $1.bytesOut }
        if let latest, latest.bytesIn > sumIn || latest.bytesOut > sumOut {
            let older = (latest.bytesIn > sumIn ? latest.bytesIn - sumIn : 0, latest.bytesOut > sumOut ? latest.bytesOut - sumOut : 0)
            placed[startedAt] = ((placed[startedAt]?.bytesIn ?? 0) &+ older.0, (placed[startedAt]?.bytesOut ?? 0) &+ older.1)
        }
        return placed.map { Slice(at: $0.key, bytesIn: $0.value.bytesIn, bytesOut: $0.value.bytesOut) }.sorted { $0.at < $1.at }
    }

    /// The timeline's `"tier|index"` counters per tier, finest first.
    private static func buckets(_ counters: [String: Counter], tiers: [Tier]) throws -> [(interval: Int64, buckets: [Int64: Counter])] {
        let known = Dictionary(tiers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byTier: [Int64: [Int64: Counter]] = [:]
        for (key, counter) in counters {
            let parts = key.split(separator: "|")
            guard parts.count == 2, let tier = known[String(parts[0])], tier.intervalSeconds > 0, let index = Int64(parts[1]) else {
                throw TrafficStatsError.corrupt("legacy timeline")
            }
            byTier[Int64(tier.intervalSeconds), default: [:]][index] = counter
        }
        return byTier.map { (interval: $0.key, buckets: $0.value) }.sorted { $0.interval < $1.interval }
    }

    // MARK: The archive's JSON, as the retired store wrote it

    private struct Envelope: Decodable {
        let format: String
        let version: Int
        let revision: UInt64
        let sealed: Data
    }
    private struct Counter: Decodable {
        let sent: UInt64
        let received: UInt64
    }
    private struct Tier: Decodable {
        let id: String
        let intervalSeconds: UInt32
    }
    private struct Limits: Decodable { let tiers: [Tier] }
    private struct Descriptor: Decodable {
        let flowID: String
        let userID: UInt32
        let processInstanceID: String
        let executablePath: String
        let remoteAddress: String
        let remotePort: UInt16?
        let verifiedHostnames: [String]
        let assertedHostname: String?
        let transport: String
        let direction: String
        let startedAt: Date
        let historicalVerdict: String
        let historicalRuleID: String?
    }
    private struct ObservationJSON: Decodable {
        let sequence: UInt64
        let observedAt: Date
        let cumulative: Counter
        let closed: Bool
    }
    private struct Timeline: Decodable { let counters: [String: Counter] }
    private struct Visible: Decodable {
        let descriptor: Descriptor
        let latest: ObservationJSON?
        let timeline: Timeline
    }
    /// A hidden flow; only its digest (the key) is used.
    private struct Hidden: Decodable {}
    private struct State: Decodable {
        let limits: Limits
        let salt: Data
        let visible: [String: Visible]
        let hidden: [String: Hidden]
        let revision: UInt64
    }
}
