import Clocks
import FileSystemPort
import Foundation
import PolicyService
import PolicyWire
import Synchronization

/// What a start does differently because the ones before it ended early.
struct StartPlan: Equatable, Sendable {
    /// Seconds to wait before anything is loaded.
    var wait: TimeInterval = 0
    /// The service's own settings file is taken back to the version it last ran well with.
    var serviceFileGoesBack = false
    /// The rules and the settings are taken back to the version before their last change.
    var changesGoBack = false
    /// The long blocklists stay on the disk and out of memory.
    var leavesOutLists = false
}

/// Counts the starts of the service that ended early, so that a crash which comes back at every start does not come back for ever. The count is
/// in a small file beside the service's settings: a start is written down as failed when it begins, and forgotten when the service has run for a
/// while (`lastingTime`). Whatever ends the service on purpose (a signal, an update) takes its start back.
///
/// The file also says which versions of the rules and settings such a start has run with for as long. Those did not crash the service, so they stay.
/// Nothing watches for a change while the service runs: how old the files are is looked at when the service ends or, after a crash, at once by the
/// next start.
///
/// The count is of one program in one boot. After a restart of the Mac, a power cut or an update everything is tried afresh.
///
/// - After two crashes the rules and settings go back to the version before the last change, unless that would open what is closed (`StepBack`) or
///   the change is older than the last lasting start.
/// - After three, or two when both files are that old, the long blocklists are left out of memory.
/// - After four starts of any kind that did not last, the service waits before it loads anything, longer each time: a loop that never ends must not
///   cost energy.
///
/// A start that is refused with an error is not a crash: what is wrong with a file is known then, and its own fallback has been tried. Taking
/// back changes would lose them for nothing, for example while the Keychain is not ready. It only counts for the wait and for the service's own
/// settings file.
public final class StartGuard: Sendable {
    /// Seconds a start has to last.
    static let lastingTime: TimeInterval = 60
    static let longestWait: TimeInterval = 300
    /// How old a change is that a lasting start has run with for `lastingTime`, with room for the moment until the next start.
    static let provenAge: TimeInterval = 75
    /// Seconds before a refused start ends when the count could not be written, as before the first setup. launchd alone would try every 2 s.
    static let uncountedWait: TimeInterval = 10

    /// The file. A flag is nil until the step was tried, then whether there was an earlier version to go back to.
    struct Record: Codable, Equatable {
        var boot: String
        var program: Program
        var starts = 0
        var crashes = 0
        var rulesWentBack: Bool?
        var settingsWentBack: Bool?
        var serviceFileWentBack: Bool?
        /// When the files that the last lasting start ran well with were last written, by name.
        var proven: [String: Date]?
        /// The last start was ended on purpose, so nobody knows how long ago that was.
        var wasEnded: Bool?

        struct Program: Codable, Equatable {
            var size: Int64
            var modified: Date
        }
    }
    private struct State {
        var plan = StartPlan()
        /// The record without this start, and with it. nil before `begin` and once this start no longer counts.
        var records: (before: Record, now: Record)?
        var isWritten = false
        /// The files this start reads, as in `Record.proven`.
        var reads: [String: Date] = [:]
        var files: [URL] = []
        /// What a start that has lasted left in the file.
        var lasting: Record?
        /// What this start and the ones before it took back.
        var repairs = StorageRepairs.none
    }

    private let file: URL
    private let programFile: URL
    private let boot: String
    private let fileSystem: any FileSystem
    private let clock: any WallClock
    private let state = Mutex(State())

    public init(settingsFile: URL, program: URL, boot: String = BootIdentity.current(), fileSystem: any FileSystem, clock: any WallClock) {
        file = Self.file(beside: settingsFile)
        programFile = program
        self.boot = boot
        self.fileSystem = fileSystem
        self.clock = clock
    }
    static func file(beside settingsFile: URL) -> URL { settingsFile.deletingLastPathComponent().appendingPathComponent("service-starts.json") }

    var plan: StartPlan { state.withLock { $0.plan } }
    /// What is not in force because of this guard, for the person.
    var repairs: StorageRepairs { state.withLock { $0.repairs } }

    // MARK: the start

    /// Reads what became of the starts before this one, decides how to go about it and writes this one down.
    public func begin() {
        let attributes = try? fileSystem.attributes(programFile)
        let program = Record.Program(size: attributes?.size ?? 0, modified: attributes?.modified ?? .distantPast)
        let found = read()
        let before =
            found.flatMap { $0.boot == boot && $0.program == program ? $0 : nil } ?? Record(boot: boot, program: program, proven: found?.proven, wasEnded: true)
        let plan = Self.plan(after: before)
        var now = before
        now.starts += 1
        now.crashes += 1
        now.wasEnded = nil
        // Written before the step is taken: one that itself ends the service is not tried again.
        if plan.changesGoBack { (now.rulesWentBack, now.settingsWentBack) = (false, false) }
        if plan.serviceFileGoesBack { now.serviceFileWentBack = false }
        state.withLock { state in
            state.plan = plan
            state.records = (before, now)
            state.repairs = Self.repairs(from: now)
            write(&state)
        }
        guard before.starts > 0 else { return }
        Log.error(.config, "\(before.starts) start(s) before this one did not last, \(before.crashes) of them crashed (\(plan.words))")
    }

    static func plan(after record: Record) -> StartPlan {
        StartPlan(
            wait: record.starts < 4 ? 0 : min(10 * pow(2, Double(min(record.starts, 20) - 4)), longestWait),
            serviceFileGoesBack: record.starts >= 2 && record.serviceFileWentBack == nil,
            changesGoBack: record.crashes >= 2 && record.rulesWentBack == nil, leavesOutLists: record.crashes >= 3)
    }

    /// Waits as long as the plan says, and takes the service's own settings file back if it says so. For the start of the program.
    public func prepare(settingsFile: URL) async throws {
        let plan = plan
        if plan.wait > 0 { try await clock.sleep(for: plan.wait) }
        guard plan.serviceFileGoesBack, try DaemonSettings.goBack(at: settingsFile, fileSystem: fileSystem) else { return }
        Log.error(.config, "The service's settings file is the version it last ran well with")
        tookBackServiceFile()
    }

    /// Writes this start down if it could not be before, because the folder was not there yet.
    public func writeIfMissing() {
        state.withLock { state in if !state.isWritten { write(&state) } }
    }

    /// Whether a start that lasted has read the file as it is now, so that its last change is not what crashes the service. Also when there is none.
    func isProven(_ file: URL) -> Bool {
        guard let modified = try? fileSystem.attributes(file).modified else { return true }
        return state.withLock { $0.records?.before.proven?[file.lastPathComponent] == modified }
    }
    /// Remembers which version of the file this start reads, in case it lasts.
    func willRead(_ file: URL) {
        let modified = modified(file)
        state.withLock { state in
            state.reads[file.lastPathComponent] = modified
            state.files.append(file)
        }
    }
    /// When a lasting start has just crashed: which of the files that one had run with long enough. For all files at once and before any of them is
    /// loaded, because loading one may be what crashes, and the next start no longer knows how old the others were.
    func lookAtAges(of files: [URL]) {
        state.withLock { state in
            guard state.isWritten, var records = state.records, records.before.starts == 0, records.before.wasEnded != true, records.before.proven != nil
            else { return }
            let old = files.filter { file in age(of: file).map { $0 >= Self.provenAge } ?? false }
            guard !old.isEmpty else { return }
            for file in old {
                records.before.proven?[file.lastPathComponent] = modified(file)
                records.now.proven?[file.lastPathComponent] = modified(file)
            }
            state.records = records
            write(&state)
        }
    }
    private func modified(_ file: URL) -> Date? { try? fileSystem.attributes(file).modified }
    /// How long before the count was last written the file was. Both dates are the disk's, and the count was written a moment ago.
    private func age(of file: URL) -> TimeInterval? {
        guard let written = modified(self.file), let changed = modified(file) else { return nil }
        return written.timeIntervalSince(changed)
    }

    func tookBack(rules: Bool = false, settings: Bool = false) {
        note { record in
            if rules { record.rulesWentBack = true }
            if settings { record.settingsWentBack = true }
        }
    }
    public func tookBackServiceFile() { note { $0.serviceFileWentBack = true } }

    private func note(_ change: (inout Record) -> Void) {
        state.withLock { state in
            guard var records = state.records else { return }
            change(&records.now)
            state.records = records
            state.repairs = Self.repairs(from: records.now)
            write(&state)
        }
    }

    private static func repairs(from record: Record) -> StorageRepairs {
        // The step back is tried after two crashes, so its flag also says that there were as many.
        StorageRepairs(
            rules: record.rulesWentBack == true, settings: record.settingsWentBack == true, emptiedLists: [],
            afterCrashes: record.rulesWentBack == nil ? nil : true, serviceFile: record.serviceFileWentBack == true ? true : nil)
    }

    // MARK: its end

    /// The service runs. Forgets the early ends once it has done so for `lastingTime`, and then calls `lasted`.
    public func runs(lasted: @escaping @Sendable () -> Void) {
        Task {
            do { try await clock.sleep(for: Self.lastingTime) } catch { return }
            let reads = state.withLock { $0.reads }
            let lasts = finish { records in
                reads.isEmpty ? nil : Record(boot: records.now.boot, program: records.now.program, proven: reads)
            }
            guard lasts else { return }
            if !reads.isEmpty { state.withLock { $0.lasting = read() } }
            lasted()
        }
    }

    /// The service ends because it was told to, so this start did not fail. One that has lasted notes what it ran well with until now.
    public func takeBack() {
        state.withLock { state in
            guard var record = state.lasting, fileSystem.exists(file) else { return }
            state.lasting = nil
            record.wasEnded = true
            guard save(record) else { return }
            for file in state.files {
                if let age = age(of: file), age >= Self.provenAge { record.proven?[file.lastPathComponent] = modified(file) }
            }
            save(record)
        }
        finish { records in
            guard records.before.starts > 0 || records.before.proven != nil else { return nil }
            var record = records.before
            record.wasEnded = true
            record.rulesWentBack = records.now.rulesWentBack
            record.settingsWentBack = records.now.settingsWentBack
            record.serviceFileWentBack = records.now.serviceFileWentBack
            return record
        }
    }

    /// The start ends with an error. Waits first when it could not be counted.
    public func refused() async {
        let isWritten = state.withLock { $0.isWritten }
        finish { records in
            var record = records.now
            record.crashes = records.before.crashes
            return record
        }
        // Nothing can cut this wait short but the end of the process.
        if !isWritten { try? await clock.sleep(for: Self.uncountedWait) }
    }

    /// Leaves `record` on the disk, or no file. Does nothing the second time.
    @discardableResult
    private func finish(leaving record: (_ records: (before: Record, now: Record)) -> Record?) -> Bool {
        state.withLock { state in
            guard let records = state.records else { return false }
            state.records = nil
            guard state.isWritten else { return true }
            if let left = record(records) { save(left) } else { try? fileSystem.remove(file) }
            return true
        }
    }

    // MARK: the file

    private func read() -> Record? { (try? fileSystem.read(file)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } }

    private func write(_ state: inout State) {
        if let now = state.records?.now { state.isWritten = save(now) }
    }
    @discardableResult
    private func save(_ record: Record) -> Bool {
        guard let data = try? JSONEncoder().encode(record) else { return false }
        // Not synced: after a power cut the count starts afresh anyway.
        return (try? fileSystem.replace(file, with: data, mode: 0o600, durable: false)) != nil
    }
}

extension StartPlan {
    /// For the log.
    fileprivate var words: String {
        let steps = [
            wait > 0 ? "waits \(Int(wait)) s" : nil, serviceFileGoesBack ? "earlier settings file" : nil,
            changesGoBack ? "earlier rules and settings" : nil, leavesOutLists ? "without blocklists" : nil
        ].compactMap { $0 }
        return steps.isEmpty ? "an ordinary start" : steps.joined(separator: ", ")
    }
}
