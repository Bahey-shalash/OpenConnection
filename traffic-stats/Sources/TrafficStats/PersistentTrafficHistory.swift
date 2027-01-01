import Clocks
import CryptoKit
import FileSystemPort
import Foundation

/// Encrypted, crash-safe persistence for `TrafficHistory`.
///
/// Layout (our design, not the vendor `ODREPLOG` format): `traffic.snapshot` is a full AES-256-GCM sealed state;
/// `traffic.log` is an append-only journal of sealed operation batches. Every record binds its sequence number as
/// authenticated data, so records cannot be reordered, replayed or spliced across files without detection.
/// Recovery = load snapshot, replay journal records newer than the snapshot, stop at the first torn or
/// unauthenticated record and truncate it. Compaction writes a new snapshot (temp file, fsync, rename: `FileSystem.replace`), then
/// swaps in a fresh journal; a crash between the two steps is safe because stale records are skipped by sequence. A compaction that
/// fails part way leaves either file replaced or not, so the next record never reuses the number the snapshot may hold, and the
/// handle is reopened on whatever the journal path holds now.
public actor PersistentTrafficHistory {
    public struct RecoveryInfo: Sendable, Equatable {
        public var replayedRecords = 0
        public var skippedStaleRecords = 0
        public var discardedTailBytes = 0
        public var createdFresh = false
        /// The generation counter had no value yet (first run, or a store from before the counter existed) and was initialised.
        public var generationCounterInitialized = false
        /// Set when a rollback was detected and `allowRollback` was true: the generation that had been recorded.
        public var acceptedRollbackFrom: UInt64?
        /// Names the name sweep had folded into "(other)" when the store opened, over the store's whole life.
        public var foldedNames: UInt64 = 0
    }

    static let snapMagic = Array("OCTSNP01".utf8)
    static let logMagic = Array("OCTLOG01".utf8)
    static let maxFile = 512 * 1024 * 1024
    static let maxRecord = 64 * 1024 * 1024

    public private(set) var history: TrafficHistory
    public private(set) var recovery = RecoveryInfo()
    private let directory: URL
    private let key: SymmetricKey
    private let durable: Bool
    private let compactionThreshold: Int
    private let clock: @Sendable () -> Int64
    private let fileSystem: any FileSystem
    private let journals: any JournalFiles
    private var handle: any JournalHandle
    /// Set when the journal can no longer be trusted (a failed append could not be repaired, or the new journal could not be opened after
    /// compaction). Every later write is refused until the store is reopened, so nothing is acknowledged behind a torn or lost record.
    private var journalFailed = false
    /// A snapshot numbered `lastSeq + 1` may be on disk (its write failed, maybe only after the rename). Recovery would take a record
    /// with that number as already in the snapshot, so an empty record uses it up first.
    private var snapshotMayHoldNextNumber = false
    /// The journal opened with records the snapshot replaced in front of newer ones (a swap failed): the next write compacts them away.
    private var journalHoldsReplacedRecords = false
    private var lastSeq: UInt64 = 0
    private var logBytes = 8
    private let counter: GenerationCounterStore?
    private var counterWritten: UInt64 = 0

    private var snapURL: URL { directory.appendingPathComponent("traffic.snapshot") }
    private var logURL: URL { directory.appendingPathComponent("traffic.log") }

    /// - Parameters:
    ///   - durable: fsync after every appended batch and snapshot.
    ///   - compactionThresholdBytes: journal size that triggers an automatic compaction.
    ///   - clock: the time in whole seconds (the service passes its own).
    public init(
        directory: URL, key: SymmetricKey, configuration: HistoryConfiguration = HistoryConfiguration(),
        durable: Bool = true, compactionThresholdBytes: Int = 4 * 1024 * 1024,
        generationProtection: GenerationProtection = .directoryFile, allowRollback: Bool = false,
        clock: @escaping @Sendable () -> Int64
    ) throws {
        try self.init(
            directory: directory, key: key, configuration: configuration, durable: durable, compactionThresholdBytes: compactionThresholdBytes,
            generationProtection: generationProtection, allowRollback: allowRollback, clock: clock, fileSystem: LiveFileSystem(),
            journals: LiveJournalFiles())
    }

    /// The same with the time read from a `WallClock` and the snapshot and counter files written through `fileSystem`; the defaults
    /// are the live ones, so the daemon's root can pass its own.
    public init(
        directory: URL, key: SymmetricKey, configuration: HistoryConfiguration = HistoryConfiguration(),
        durable: Bool = true, compactionThresholdBytes: Int = 4 * 1024 * 1024,
        generationProtection: GenerationProtection = .directoryFile, allowRollback: Bool = false,
        wallClock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem()
    ) throws {
        try self.init(
            directory: directory, key: key, configuration: configuration, durable: durable, compactionThresholdBytes: compactionThresholdBytes,
            generationProtection: generationProtection, allowRollback: allowRollback, clock: { Int64(wallClock.now().timeIntervalSince1970) },
            fileSystem: fileSystem, journals: LiveJournalFiles())
    }

    /// The designated initializer: every file operation goes through `fileSystem` and the journal handle through `journals`.
    init(
        directory: URL, key: SymmetricKey, configuration: HistoryConfiguration, durable: Bool, compactionThresholdBytes: Int,
        generationProtection: GenerationProtection, allowRollback: Bool, clock: @escaping @Sendable () -> Int64, fileSystem: any FileSystem,
        journals: any JournalFiles
    ) throws {
        guard key.bitCount == 256 else { throw TrafficStatsError.invalidConfiguration("256-bit key required") }
        self.clock = clock
        self.fileSystem = fileSystem
        self.journals = journals
        self.directory = directory
        self.key = key
        self.durable = durable
        self.compactionThreshold = max(compactionThresholdBytes, 4096)
        try storeIO("create directory") { try fileSystem.createDirectory(directory, mode: 0o700) }
        let snap = directory.appendingPathComponent("traffic.snapshot")
        let log = directory.appendingPathComponent("traffic.log")
        var info = RecoveryInfo()
        let counter = generationProtection.counter(in: directory, key: key, durable: durable, fileSystem: fileSystem)
        var recorded: UInt64?
        var h: TrafficHistory
        var sseq: UInt64 = 0
        if fileSystem.exists(snap) {
            // Proves the key before the counter is read.
            (h, sseq) = try Self.loadSnapshot(snap, key: key, configuration: configuration, fileSystem: fileSystem)
            recorded = try counter?.load()
        } else {
            guard !fileSystem.exists(log) else { throw TrafficStatsError.corrupt("journal without snapshot") }
            // A recorded generation with no store means the files were removed.
            recorded = try counter?.load()
            if let r = recorded, r > 0, !allowRollback { throw TrafficStatsError.rollbackDetected(recorded: r, found: 0) }
            h = try TrafficHistory(configuration: configuration)
            try Self.writeSnapshot(h, seq: 0, to: snap, key: key, durable: durable, fileSystem: fileSystem)
            info.createdFresh = true
        }
        // Journal.
        var goodEnd = 8
        var last = sseq
        var needsReset = false
        if fileSystem.exists(log) {
            let size = try storeIO("journal size") { Int(try fileSystem.attributes(log).size) }
            guard size <= Self.maxFile else { throw TrafficStatsError.corrupt("journal size") }
            let data = [UInt8](try storeIO("read journal") { try fileSystem.read(log) })
            if data.count < 8 {
                needsReset = true
            } else {
                guard Array(data[0..<8]) == Self.logMagic else { throw TrafficStatsError.corrupt("journal magic") }
                var pos = 8
                var expected = sseq + 1
                scan: while pos + 12 <= data.count {
                    let len = Int(data[pos]) | Int(data[pos + 1]) << 8 | Int(data[pos + 2]) << 16 | Int(data[pos + 3]) << 24
                    guard len >= 28, len <= Self.maxRecord, pos + 12 + len <= data.count else { break }
                    var seq: UInt64 = 0
                    for i in 0..<8 { seq |= UInt64(data[pos + 4 + i]) << UInt64(8 * i) }
                    guard let plain = Self.open(Data(data[(pos + 12)..<(pos + 12 + len)]), seq: seq, magic: Self.logMagic, key: key) else { break }
                    if seq <= sseq {
                        info.skippedStaleRecords += 1
                    } else {
                        guard seq == expected else { break scan }
                        var r = ByteReader([UInt8](plain))
                        let n = try r.count()
                        for _ in 0..<n { h.apply(try HistoryOperation.decode(from: &r)) }
                        guard r.atEnd else { throw TrafficStatsError.corrupt("record trailing bytes") }
                        expected += 1
                        last = seq
                        info.replayedRecords += 1
                    }
                    pos += 12 + len
                    goodEnd = pos
                }
                if goodEnd < data.count {
                    info.discardedTailBytes = data.count - goodEnd
                    try journals.truncate(log, to: UInt64(goodEnd))
                }
                // With newer records behind the replaced ones, those are only in this journal: emptying it would lose them.
                if info.skippedStaleRecords > 0, info.replayedRecords == 0 { needsReset = true }
            }
        } else {
            needsReset = true
        }
        if needsReset || !fileSystem.exists(log) {
            try Self.writeLog(header: log, durable: durable, fileSystem: fileSystem)
            goodEnd = 8
        }
        // Anti-rollback: the recovered generation must not be older than the one last recorded outside the store.
        if let r = recorded, last < r {
            guard allowRollback else { throw TrafficStatsError.rollbackDetected(recorded: r, found: last) }
            info.acceptedRollbackFrom = r
        }
        if counter != nil, recorded == nil { info.generationCounterInitialized = true }
        if let counter, recorded == nil || recorded != last { try counter.store(last) }
        let fh = try journals.openAppending(log)
        self.counter = counter
        self.counterWritten = last
        self.handle = fh
        self.history = h
        self.lastSeq = last
        self.logBytes = goodEnd
        self.journalHoldsReplacedRecords = !needsReset && info.skippedStaleRecords > 0
        info.foldedNames = h.foldedNames
        self.recovery = info
    }

    deinit { handle.close() }

    // MARK: Public API

    /// Journals then applies a batch. Returns per-reason rejection counts; rejected events are journaled too
    /// (replay rejects them identically).
    @discardableResult
    public func ingest(_ events: [TrafficEvent]) throws -> IngestReport {
        var report = IngestReport()
        // Events from the future are refused before journaling: replay has no wall clock.
        let limit = clock() + history.configuration.maxFutureSkew
        var events = events
        if events.contains(where: { $0.at > limit }) {
            let kept = events.filter { $0.at <= limit }
            report.rejected[.timeOutOfRange] = events.count - kept.count
            events = kept
        }
        var i = 0
        while i < events.count {
            let chunk = events[i..<min(i + 10_000, events.count)]
            try append(chunk.map { .event($0) })
            for e in chunk {
                if let why = history.apply(.event(e)) { report.rejected[why, default: 0] += 1 } else { report.accepted += 1 }
            }
            i += chunk.count
        }
        try compactIfNeeded()
        try syncCounter()
        return report
    }

    /// Monotonic count of committed changes (journal batches and compactions) over the whole life of the store.
    public var generation: UInt64 { lastSeq }

    public func advance(to time: Int64) throws {
        guard time <= clock() + history.configuration.maxFutureSkew else { throw TrafficStatsError.invalidConfiguration("time in the future") }
        try append([.advance(to: time)])
        history.apply(.advance(to: time))
        try compactIfNeeded()
        try syncCounter()
    }

    public func recordRuleMatch(ruleID: String, at: Int64, userID: UInt32 = 0) throws {
        guard at <= clock() + history.configuration.maxFutureSkew else { throw TrafficStatsError.invalidConfiguration("time in the future") }
        let op = HistoryOperation.ruleMatch(ruleID: ruleID, at: at, userID: userID)
        try append([op])
        history.apply(op)
        try compactIfNeeded()
        try syncCounter()
    }

    /// Journals then applies the filter's latest accepted report of a stored connection. Returns why it was refused, if it was.
    @discardableResult
    public func recordReport(connectionID: String, state: ReportState, userID: UInt32 = 0) throws -> RejectReason? {
        guard state.reportedAt <= clock() + history.configuration.maxFutureSkew else { throw TrafficStatsError.invalidConfiguration("time in the future") }
        let op = HistoryOperation.report(connectionID: connectionID, state: state, userID: userID)
        try append([op])
        let why = history.apply(op)
        try compactIfNeeded()
        try syncCounter()
        return why
    }

    /// Journals then applies a batch of any operations in one record, so a provider report (its data, close and report state) costs
    /// one append. An operation more than `maxFutureSkew` ahead of the clock is refused before journaling, as in `ingest`. Returns
    /// why each operation was refused (nil when it was applied), in order.
    @discardableResult
    public func record(_ operations: [HistoryOperation]) throws -> [RejectReason?] {
        let limit = clock() + history.configuration.maxFutureSkew
        let kept = operations.filter { $0.time <= limit }
        if !kept.isEmpty { try append(kept) }
        let outcome = operations.map { op -> RejectReason? in op.time > limit ? .timeOutOfRange : history.apply(op) }
        try compactIfNeeded()
        try syncCounter()
        return outcome
    }

    /// Imports the retired store's archive (history-store-design.md, section 4, rules 1 to 3) and compacts, so the import is durable
    /// when this returns and the archive may be deleted. Running it again changes nothing.
    @discardableResult
    public func importLegacy(_ archive: LegacyConnectionHistoryArchive) throws -> LegacyImportReport {
        let report = history.importLegacy(archive)
        try compact()
        return report
    }

    /// True while the files still name something that is gone here: connections hidden in memory only, or a compaction that failed.
    public private(set) var hasUnwrittenChanges = false

    /// Hides connections for every query from now on and leaves the files to a later `compact()`, which costs the same for one as for many.
    public func hideInMemory(connectionIDs: [String], userID: UInt32) {
        if history.hide(connectionIDs: connectionIDs, userID: userID) > 0 { hasUnwrittenChanges = true }
    }

    /// Hides connections and compacts immediately so neither the snapshot nor the journal still holds their details.
    /// Not secure erasure: earlier files, backups and filesystem snapshots may still contain them.
    @discardableResult
    public func hide(connectionIDs: [String], userID: UInt32? = nil) throws -> Int {
        let n = history.hide(connectionIDs: connectionIDs, userID: userID)
        try writeHides(n)
        return n
    }

    /// The same for the users of `scope`, written once.
    @discardableResult
    public func hide(connectionIDs: [String], scope: UserScope) throws -> Int {
        let n = history.hide(connectionIDs: connectionIDs, scope: scope)
        try writeHides(n)
        return n
    }

    @discardableResult
    public func hide(matching filter: ConnectionFilter, userID: UInt32? = nil) throws -> Int {
        let n = history.hide(matching: filter, userID: userID)
        try writeHides(n)
        return n
    }

    private func writeHides(_ count: Int) throws {
        guard count > 0 else { return }
        hasUnwrittenChanges = true
        try compact()
    }

    /// Erases the history of every user (`TrafficHistory.eraseHistory`) and compacts at once, so neither the snapshot nor the journal
    /// holds it and the generation moves on: an older copy of the files is refused. Not secure erasure: earlier files, backups and
    /// filesystem snapshots may still contain it. When the compaction fails the state is erased in memory only; erasing again retries it.
    @discardableResult
    public func eraseHistory(includingRuleUsage: Bool = false) throws -> ErasedHistory {
        let erased = history.eraseHistory(includingRuleUsage: includingRuleUsage)
        try compact()
        return erased
    }

    /// Forgets usage statistics of deleted rules and compacts at once: one rewrite and one generation for the whole batch, however many
    /// rules it names, and none when the store knew nothing of them. When the compaction fails the state is forgotten in memory only, and
    /// `hasUnwrittenChanges` asks for another.
    public func forgetRules(_ ruleIDs: some Sequence<String>, userID: UInt32? = nil) throws {
        guard history.forgetRules(ruleIDs, userID: userID) else { return }
        hasUnwrittenChanges = true
        try compact()
    }

    /// Writes a fresh snapshot and an empty journal.
    public func compact() throws {
        // A compaction is a committed state change too (hide and forgetRules are only visible in the snapshot), so it
        // takes a new generation: restoring the snapshot from before it is then detectable.
        let next = lastSeq + 1
        do {
            try Self.writeSnapshot(history, seq: next, to: snapURL, key: key, durable: durable, fileSystem: fileSystem)
        } catch {
            snapshotMayHoldNextNumber = true
            throw error
        }
        lastSeq = next
        snapshotMayHoldNextNumber = false
        hasUnwrittenChanges = false
        history.endNameSweepPauses()
        // The new journal is created and opened before the old handle is given up.
        do {
            try Self.writeLog(header: logURL, durable: durable, fileSystem: fileSystem)
        } catch {
            followJournalPath()
            throw error
        }
        do {
            let fresh = try journals.openAppending(logURL)
            handle.close()
            handle = fresh
        } catch {
            // The old journal was replaced by the rename, so the old handle now points at an unlinked file.
            journalFailed = true
            throw TrafficStatsError.io("journal reopen failed")
        }
        logBytes = 8
        journalHoldsReplacedRecords = false
        try syncCounter()
    }

    /// After a failed journal swap: the rename may or may not have happened, so the old handle may point at an unlinked file.
    private func followJournalPath() {
        do {
            let current = try journals.openAppending(logURL)
            handle.close()
            handle = current
            let size = Int(try fileSystem.attributes(logURL).size)
            // A new journal whose directory entry was not synced: a power cut could bring the old one back and drop what was
            // appended to the new one, so a durable store acknowledges nothing more.
            if size != logBytes, durable { journalFailed = true }
            logBytes = size
        } catch {
            journalFailed = true
        }
    }

    public var journalBytes: Int { logBytes }

    // MARK: Test seams

    /// Closes the journal handle the way a failed repair leaves it, so tests can provoke a failed append.
    func closeJournalHandleForTesting() { handle.close() }
    /// Opens a working journal handle again without touching `journalFailed`.
    func reopenJournalHandleForTesting() throws { handle = try journals.openAppending(logURL) }

    // MARK: Internals

    private func syncCounter() throws {
        guard let counter, counterWritten != lastSeq else { return }
        do { try counter.store(lastSeq) } catch { throw TrafficStatsError.io("generation counter not updated; the change itself is committed") }
        counterWritten = lastSeq
    }

    private func compactIfNeeded() throws { if logBytes >= compactionThreshold || journalHoldsReplacedRecords { try compact() } }

    /// Leaves out what recovery could not read: one such operation, and the next start would take the whole journal for damaged. Applying
    /// it refuses it as invalid.
    private func append(_ operations: [HistoryOperation]) throws {
        let ops = operations.filter(\.isReadable)
        guard !ops.isEmpty else { return }
        guard !journalFailed else { throw TrafficStatsError.io("journal unusable until the store is reopened") }
        // Written at once: a journal is replayed without a clock.
        if history.follow(clock: clock()) { try compact() }
        if snapshotMayHoldNextNumber {
            try writeRecord([])
            snapshotMayHoldNextNumber = false
        }
        try writeRecord(ops)
    }

    private func writeRecord(_ ops: [HistoryOperation]) throws {
        var w = ByteWriter(reserve: ops.count * 48)
        w.uv(UInt64(ops.count))
        for op in ops { op.encode(into: &w) }
        let seq = lastSeq + 1
        let sealed = try Self.seal(w.bytes, seq: seq, magic: Self.logMagic, key: key)
        var rec = Data(capacity: sealed.count + 12)
        let len = UInt32(sealed.count)
        for i in 0..<4 { rec.append(UInt8((len >> UInt32(8 * i)) & 0xff)) }
        for i in 0..<8 { rec.append(UInt8((seq >> UInt64(8 * i)) & 0xff)) }
        rec.append(sealed)
        do {
            try handle.append(rec, sync: durable)
        } catch {
            // Drop whatever part of the record reached the file. If that repair fails too, a later append would land behind the torn
            // record and recovery would discard it, so the journal is closed to further writes instead.
            do {
                try handle.truncate(to: UInt64(logBytes))
            } catch {
                journalFailed = true
            }
            throw TrafficStatsError.io("journal append failed")
        }
        lastSeq = seq
        logBytes += rec.count
    }

    private static func aad(_ magic: [UInt8], _ seq: UInt64) -> Data {
        var d = Data(magic)
        for i in 0..<8 { d.append(UInt8((seq >> UInt64(8 * i)) & 0xff)) }
        return d
    }
    private static func seal(_ plain: [UInt8], seq: UInt64, magic: [UInt8], key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, authenticating: aad(magic, seq))
        guard let c = box.combined else { throw TrafficStatsError.io("seal") }
        return c
    }
    private static func open<D: DataProtocol>(_ combined: D, seq: UInt64, magic: [UInt8], key: SymmetricKey) -> Data? {
        guard let box = try? AES.GCM.SealedBox(combined: combined) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: aad(magic, seq))
    }

    private static func loadSnapshot(_ url: URL, key: SymmetricKey, configuration: HistoryConfiguration, fileSystem: any FileSystem) throws -> (
        TrafficHistory, UInt64
    ) {
        let size = try storeIO("snapshot size") { Int(try fileSystem.attributes(url).size) }
        guard size >= 16 + 28, size <= maxFile else { throw TrafficStatsError.corrupt("snapshot size") }
        let d = try storeIO("read snapshot") { try fileSystem.read(url) }
        guard d.count >= 16 + 28, d.prefix(8).elementsEqual(snapMagic) else { throw TrafficStatsError.corrupt("snapshot magic") }
        var seq: UInt64 = 0
        for i in 0..<8 { seq |= UInt64(d[d.startIndex + 8 + i]) << UInt64(8 * i) }
        guard let plain = open(d.dropFirst(16), seq: seq, magic: snapMagic, key: key) else { throw TrafficStatsError.wrongKeyOrCorrupt }
        return (try TrafficHistory.decodeSnapshot([UInt8](plain), configuration: configuration), seq)
    }

    static func writeSnapshot(_ h: TrafficHistory, seq: UInt64, to url: URL, key: SymmetricKey, durable: Bool, fileSystem: any FileSystem) throws {
        var head = Data(snapMagic)
        for i in 0..<8 { head.append(UInt8((seq >> UInt64(8 * i)) & 0xff)) }
        // Header and sealed body go to the file one after the other; joining them first would copy the whole snapshot once more.
        let sealed = try seal(h.encodeSnapshot(), seq: seq, magic: snapMagic, key: key)
        try atomicWrite(to: url, durable: durable, fileSystem: fileSystem) { sink in
            try sink.write(head)
            try sink.write(sealed)
        }
    }

    static func writeLog(header url: URL, durable: Bool, fileSystem: any FileSystem) throws {
        try atomicWrite(to: url, durable: durable, fileSystem: fileSystem) { sink in try sink.write(Data(logMagic)) }
    }

    /// The one atomic replace of both store files: the file system's temporary file, sync, rename and directory sync.
    private static func atomicWrite(to url: URL, durable: Bool, fileSystem: any FileSystem, _ body: (any FileSink) throws -> Void) throws {
        do { try fileSystem.replace(url, mode: 0o600, durable: durable, writing: body) } catch { throw TrafficStatsError.io("write \(url.lastPathComponent)") }
    }
}

/// Runs a file-system call and reports its failure as a store error naming `what`.
private func storeIO<T>(_ what: String, _ body: () throws -> T) throws -> T {
    do { return try body() } catch { throw TrafficStatsError.io(what) }
}
