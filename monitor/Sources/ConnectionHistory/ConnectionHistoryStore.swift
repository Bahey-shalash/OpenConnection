import Clocks
import CryptoKit
import FileSystemPort
import Foundation
import PolicyWire

struct TimelineState: Codable, Equatable, Sendable {
    var counters: [String: TrafficCounter] = [:]
    mutating func add(_ delta: TrafficCounter, at date: Date, tiers: [TimelineTier]) throws {
        guard delta.sent != 0 || delta.received != 0 else { return }
        for tier in tiers {
            let index = UInt64(date.timeIntervalSince1970 / Double(tier.intervalSeconds))
            let key = "\(tier.id)|\(index)"
            counters[key] = try (counters[key] ?? TrafficCounter()).adding(delta)
        }
    }
    mutating func merge(_ other: Self) throws {
        for (key, counter) in other.counters { counters[key] = try (counters[key] ?? TrafficCounter()).adding(counter) }
    }
    mutating func prune(at now: Date, tiers: [TimelineTier]) {
        let known = Dictionary(uniqueKeysWithValues: tiers.map { ($0.id, $0) })
        counters = counters.filter { key, _ in
            let pieces = key.split(separator: "|")
            guard pieces.count == 2, let tier = known[String(pieces[0])], let index = UInt64(pieces[1]) else { return false }
            return Double(index) * Double(tier.intervalSeconds) + Double(tier.intervalSeconds) > now.timeIntervalSince1970 - Double(tier.retentionSeconds)
        }
    }
    func snapshot(tiers: [TimelineTier]) -> [TimelineBucket] {
        let known = Dictionary(uniqueKeysWithValues: tiers.map { ($0.id, $0) })
        return counters.compactMap { key, counter in
            let pieces = key.split(separator: "|")
            guard pieces.count == 2, let tier = known[String(pieces[0])], let index = UInt64(pieces[1]) else { return nil }
            return TimelineBucket(tierID: tier.id, start: Date(timeIntervalSince1970: Double(index) * Double(tier.intervalSeconds)), traffic: counter)
        }.sorted { $0.tierID == $1.tierID ? $0.start < $1.start : $0.tierID < $1.tierID }
    }
}
struct VisibleState: Codable, Sendable {
    var descriptor: ConnectionDescriptor
    var latest: TrafficObservation?
    var timeline = TimelineState()
}
struct HiddenBaseline: Codable, Sendable {
    var userID: UInt32
    var latest: TrafficObservation?
    var hiddenAt: Date
}
struct UserState: Codable, Sendable {
    var total = TrafficCounter()
    var hidden = TrafficCounter()
    var opened: UInt64 = 0
    var hiddenCount: UInt64 = 0
    var timeline = TimelineState()
    var hiddenTimeline = TimelineState()
}
struct HistoryState: Codable, Sendable {
    var limits: HistoryLimits
    var salt: Data
    var watermark: Date
    var visible: [String: VisibleState] = [:]
    var hidden: [String: HiddenBaseline] = [:]
    var users: [UInt32: UserState] = [:]
    var revision: UInt64 = 0
}

/// The host must authenticate event provenance and viewer UIDs. This actor is not an IPC authenticator.
/// All events refer to globally unique flow IDs; ID reuse is unsupported even after retention retires a flow.
/// Operations take the time as `now:`; when a caller leaves it out the store reads its own clock.
public actor ConnectionHistoryStore {
    var state: HistoryState
    /// What the last `saveEncrypted` wrote; see there.
    var lastSave: SaveMark?
    /// How far (seconds) the newest `now` handed to an operation lay behind the stored watermark: a wall clock that was stepped back.
    /// Not persisted; 0 until it happens. Maintenance runs on the watermark meanwhile, so recording does not stop.
    public private(set) var clockSkew: TimeInterval = 0
    /// The time for an operation that is not given one, and the files `saveEncrypted` writes. Both default to the live ones; the daemon
    /// passes its own.
    let clock: any WallClock
    let fileSystem: any FileSystem
    public init(limits: HistoryLimits = HistoryLimits(), clock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem()) throws {
        try Self.validate(limits)
        let key = SymmetricKey(size: .bits256)
        state = HistoryState(limits: limits, salt: key.withUnsafeBytes { Data($0) }, watermark: Date(timeIntervalSince1970: 0))
        self.clock = clock
        self.fileSystem = fileSystem
    }
    init(restoring state: HistoryState, clock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem()) throws {
        try Self.validateState(state)
        self.state = state
        self.clock = clock
        self.fileSystem = fileSystem
    }

    public func open(_ descriptor: ConnectionDescriptor, now: Date? = nil) throws {
        let now = now ?? clock.now()
        try Self.validate(descriptor)
        var next = state
        try maintain(&next, at: now)
        let key = Self.visibleKey(descriptor.flowID, descriptor.userID)
        let hiddenKey = Self.hiddenKey(descriptor.flowID, descriptor.userID, salt: next.salt)
        // Once hidden, even an exact descriptor replay cannot recreate its identifying details.
        if next.hidden[hiddenKey] != nil {
            state = next
            return
        }
        if let existing = next.visible[key] {
            guard existing.descriptor == descriptor else { throw HistoryError.identityConflict }
            state = next
            return
        }
        guard descriptor.startedAt <= now,
            descriptor.startedAt.timeIntervalSince1970 >= next.watermark.timeIntervalSince1970 - Double(next.limits.closedDetailRetentionSeconds)
        else { throw HistoryError.staleObservation }
        if next.visible.count >= next.limits.maximumVisibleFlows { Self.retireIdleOpenFlows(&next) }
        guard next.visible.count < next.limits.maximumVisibleFlows else { throw HistoryError.capacityExceeded }
        guard next.users[descriptor.userID] != nil || next.users.count < next.limits.maximumUsers else { throw HistoryError.capacityExceeded }
        var user = next.users[descriptor.userID] ?? UserState()
        let (opened, overflow) = user.opened.addingReportingOverflow(1)
        guard !overflow else { throw HistoryError.counterOverflow }
        user.opened = opened
        next.users[descriptor.userID] = user
        next.visible[key] = VisibleState(descriptor: descriptor)
        try commit(next)
    }

    public func observe(flowID: String, userID: UInt32, _ observation: TrafficObservation, now: Date? = nil) throws {
        let now = now ?? clock.now()
        try Self.validateDate(observation.observedAt)
        var next = state
        try maintain(&next, at: now)
        guard observation.observedAt <= now else { throw HistoryError.staleObservation }
        let key = Self.visibleKey(flowID, userID)
        let digest = Self.hiddenKey(flowID, userID, salt: next.salt)
        guard var user = next.users[userID] else { throw HistoryError.unknownFlow }
        if var visible = next.visible[key] {
            guard observation.observedAt >= visible.descriptor.startedAt else { throw HistoryError.staleObservation }
            guard let delta = try Self.accept(observation, after: visible.latest) else {
                state = next
                return
            }
            visible.latest = observation
            try visible.timeline.add(delta, at: observation.observedAt, tiers: next.limits.tiers)
            user.total = try user.total.adding(delta)
            try user.timeline.add(delta, at: observation.observedAt, tiers: next.limits.tiers)
            next.visible[key] = visible
        } else if var baseline = next.hidden[digest] {
            guard let delta = try Self.accept(observation, after: baseline.latest) else {
                state = next
                return
            }
            baseline.latest = observation
            user.total = try user.total.adding(delta)
            user.hidden = try user.hidden.adding(delta)
            try user.timeline.add(delta, at: observation.observedAt, tiers: next.limits.tiers)
            try user.hiddenTimeline.add(delta, at: observation.observedAt, tiers: next.limits.tiers)
            next.hidden[digest] = baseline
        } else {
            throw HistoryError.unknownFlow
        }
        next.users[userID] = user
        // A late accepted observation can belong to an expired bucket; never revive old timeline data.
        try maintain(&next, at: now)
        try commit(next)
    }

    /// Irreversibly discards saved ID, process, destination, hostname, historical verdict and per-flow timeline.
    /// Minimal salted correlation and cumulative counters remain so future increments do not double count.
    public func hide(flowID: String, userID: UInt32, now: Date? = nil) throws {
        let now = now ?? clock.now()
        var next = state
        try maintain(&next, at: now)
        let key = Self.visibleKey(flowID, userID)
        let digest = Self.hiddenKey(flowID, userID, salt: next.salt)
        if next.hidden[digest] != nil {
            state = next
            return
        }
        guard let visible = next.visible.removeValue(forKey: key), var user = next.users[userID] else { throw HistoryError.unknownFlow }
        if next.hidden.count >= next.limits.maximumHiddenBaselines { Self.retireIdleOpenFlows(&next) }
        guard next.hidden.count < next.limits.maximumHiddenBaselines else { throw HistoryError.capacityExceeded }
        user.hidden = try user.hidden.adding(visible.latest?.cumulative ?? TrafficCounter())
        try user.hiddenTimeline.merge(visible.timeline)
        let (count, overflow) = user.hiddenCount.addingReportingOverflow(1)
        guard !overflow else { throw HistoryError.counterOverflow }
        user.hiddenCount = count
        next.users[userID] = user
        next.hidden[digest] = HiddenBaseline(userID: userID, latest: visible.latest, hiddenAt: now)
        try commit(next)
    }

    /// Self-only visibility. The platform must derive viewerUID from authenticated connection metadata.
    public func snapshot(viewerUID: UInt32, now: Date? = nil) throws -> UserHistorySnapshot {
        let now = now ?? clock.now()
        var next = state
        try maintain(&next, at: now)
        state = next
        let user = state.users[viewerUID] ?? UserState()
        var connections: [ConnectionRecord] = []
        for visible in state.visible.values where visible.descriptor.userID == viewerUID {
            let timeline = visible.timeline.snapshot(tiers: state.limits.tiers)
            connections.append(ConnectionRecord(descriptor: visible.descriptor, latest: visible.latest, timeline: timeline))
        }
        connections.sort { left, right in
            if left.descriptor.startedAt == right.descriptor.startedAt { return left.descriptor.flowID < right.descriptor.flowID }
            return left.descriptor.startedAt < right.descriptor.startedAt
        }
        return UserHistorySnapshot(
            userID: viewerUID, totalTraffic: user.total, hiddenTraffic: user.hidden,
            connectionsOpened: user.opened, hiddenConnections: user.hiddenCount,
            connections: connections, timeline: user.timeline.snapshot(tiers: state.limits.tiers),
            hiddenTimeline: user.hiddenTimeline.snapshot(tiers: state.limits.tiers))
    }

    public func prune(at now: Date) throws {
        var next = state
        try maintain(&next, at: now)
        try commit(next)
    }

    private func commit(_ next: HistoryState) throws {
        var result = next
        try Self.validateBudget(result)
        guard result.revision < UInt64.max else { throw HistoryError.counterOverflow }
        result.revision += 1
        state = result
    }
    private func maintain(_ next: inout HistoryState, at now: Date) throws {
        try Self.validateDate(now)
        // A clock stepped back (a wrong clock corrected, sleep, an NTP step) must not stop recording: maintenance runs on the watermark
        // until real time passes it again.
        if now < next.watermark { clockSkew = next.watermark.timeIntervalSince(now) }
        let now = max(now, next.watermark)
        next.watermark = now
        let cutoff = now.addingTimeInterval(-Double(next.limits.closedDetailRetentionSeconds))
        next.visible = next.visible.filter { _, value in
            guard let latest = value.latest else { return true }
            return !(latest.closed && latest.observedAt < cutoff)
        }
        next.hidden = next.hidden.filter { _, value in
            guard let latest = value.latest else { return true }
            return !(latest.closed && latest.observedAt < cutoff)
        }
        for key in Array(next.visible.keys) { next.visible[key]?.timeline.prune(at: now, tiers: next.limits.tiers) }
        for uid in Array(next.users.keys) {
            next.users[uid]?.timeline.prune(at: now, tiers: next.limits.tiers)
            next.users[uid]?.hiddenTimeline.prune(at: now, tiers: next.limits.tiers)
        }
    }
    /// A flow that never reported closed (a restarted provider, a lost close report) would hold its place for good. When a table is full,
    /// the flows and hidden baselines idle for longer than the closed-detail retention give theirs up, as closed ones already do after
    /// it. Until then an idle flow that may still be open stays listed. Counters are unaffected, and the retired flow cannot be opened
    /// again: its start lies before the admission cutoff.
    static func retireIdleOpenFlows(_ next: inout HistoryState) {
        let cutoff = next.watermark.addingTimeInterval(-Double(next.limits.closedDetailRetentionSeconds))
        next.visible = next.visible.filter { _, value in (value.latest?.observedAt ?? value.descriptor.startedAt) >= cutoff }
        next.hidden = next.hidden.filter { _, value in (value.latest?.observedAt ?? value.hiddenAt) >= cutoff }
    }
    static func visibleKey(_ id: String, _ uid: UInt32) -> String { "\(uid)|\(id)" }
    static func hiddenKey(_ id: String, _ uid: UInt32, salt: Data) -> String {
        SHA256.hash(data: salt + Data("\(uid)|\(id)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func accept(_ new: TrafficObservation, after prior: TrafficObservation?) throws -> TrafficCounter? {
        guard let prior else { return new.cumulative }
        if new.sequence == prior.sequence {
            guard new == prior else { throw HistoryError.duplicateSequenceConflict }
            return nil
        }
        guard !prior.closed else { throw HistoryError.alreadyClosed }
        guard new.sequence > prior.sequence, new.observedAt >= prior.observedAt else { throw HistoryError.staleObservation }
        return try new.cumulative.delta(from: prior.cumulative)
    }
    static func validateDate(_ date: Date) throws {
        let value = date.timeIntervalSince1970
        guard value.isFinite, value >= 0, value < 253_402_300_800 else { throw HistoryError.invalidInput("Invalid timestamp") }
    }
    static func validate(_ descriptor: ConnectionDescriptor) throws {
        try validateDate(descriptor.startedAt)
        guard !descriptor.flowID.isEmpty, descriptor.flowID.utf8.count <= 128,
            !descriptor.processInstanceID.isEmpty, descriptor.processInstanceID.utf8.count <= 1024,
            !descriptor.executablePath.isEmpty, descriptor.executablePath.utf8.count <= 4096,
            !descriptor.remoteAddress.isEmpty, descriptor.remoteAddress.utf8.count <= 512,
            descriptor.verifiedHostnames.count <= 64,
            descriptor.verifiedHostnames.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 253 }),
            descriptor.assertedHostname.map({ $0.utf8.count <= 253 }) ?? true
        else { throw HistoryError.invalidInput("Oversized or empty descriptor") }
    }
    static func validate(_ limits: HistoryLimits) throws {
        guard (1...100_000).contains(limits.maximumVisibleFlows), (1...100_000).contains(limits.maximumHiddenBaselines),
            (1...1024).contains(limits.maximumUsers), (1...2_000_000).contains(limits.maximumTimelineBuckets), limits.closedDetailRetentionSeconds > 0,
            !limits.tiers.isEmpty, limits.tiers.count <= 16,
            Set(limits.tiers.map(\.id)).count == limits.tiers.count
        else { throw HistoryError.invalidInput("Invalid history limits") }
        for tier in limits.tiers {
            guard !tier.id.isEmpty, tier.id.utf8.count <= 64, !tier.id.contains("|"),
                tier.intervalSeconds > 0, tier.retentionSeconds >= tier.intervalSeconds,
                tier.retentionSeconds / tier.intervalSeconds <= 100_000
            else { throw HistoryError.invalidInput("Invalid timeline tier") }
        }
    }
    static func validateBudget(_ state: HistoryState) throws {
        var count = 0
        for visible in state.visible.values {
            count += visible.timeline.counters.count
            guard count <= state.limits.maximumTimelineBuckets else { throw HistoryError.capacityExceeded }
        }
        for user in state.users.values {
            count += user.timeline.counters.count + user.hiddenTimeline.counters.count
            guard count <= state.limits.maximumTimelineBuckets else { throw HistoryError.capacityExceeded }
        }
    }
    static func validateState(_ state: HistoryState) throws {
        try validate(state.limits)
        try validateDate(state.watermark)
        try validateBudget(state)
        guard state.salt.count == 32, state.visible.count <= state.limits.maximumVisibleFlows,
            state.hidden.count <= state.limits.maximumHiddenBaselines,
            state.users.count <= state.limits.maximumUsers
        else { throw HistoryError.archiveInvalid }
        let tierMap = Dictionary(uniqueKeysWithValues: state.limits.tiers.map { ($0.id, $0) })
        func validateTimeline(_ timeline: TimelineState) throws {
            for key in timeline.counters.keys {
                let parts = key.split(separator: "|")
                guard parts.count == 2, let tier = tierMap[String(parts[0])], let index = UInt64(parts[1]),
                    Double(index) * Double(tier.intervalSeconds) <= state.watermark.timeIntervalSince1970
                else { throw HistoryError.archiveInvalid }
            }
        }
        for (key, visible) in state.visible {
            try validate(visible.descriptor)
            guard key == visibleKey(visible.descriptor.flowID, visible.descriptor.userID),
                state.users[visible.descriptor.userID] != nil,
                visible.descriptor.startedAt <= state.watermark,
                state.hidden[hiddenKey(visible.descriptor.flowID, visible.descriptor.userID, salt: state.salt)] == nil
            else { throw HistoryError.archiveInvalid }
            if let latest = visible.latest {
                try validateDate(latest.observedAt)
                guard latest.observedAt >= visible.descriptor.startedAt, latest.observedAt <= state.watermark else { throw HistoryError.archiveInvalid }
            }
            try validateTimeline(visible.timeline)
        }
        for (digest, baseline) in state.hidden {
            guard digest.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                state.users[baseline.userID] != nil, baseline.hiddenAt <= state.watermark
            else { throw HistoryError.archiveInvalid }
            try validateDate(baseline.hiddenAt)
            if let latest = baseline.latest {
                try validateDate(latest.observedAt)
                guard latest.observedAt <= state.watermark else { throw HistoryError.archiveInvalid }
            }
        }
        for user in state.users.values {
            guard user.hidden.sent <= user.total.sent, user.hidden.received <= user.total.received,
                user.hiddenCount <= user.opened
            else { throw HistoryError.archiveInvalid }
            try validateTimeline(user.timeline)
            try validateTimeline(user.hiddenTimeline)
        }
    }
}
