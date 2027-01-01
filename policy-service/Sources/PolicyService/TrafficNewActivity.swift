import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import TrafficStats

extension TrafficStatsHub {
    /// Builds noted within this time are written together.
    static let buildSaveDelay: TimeInterval = 60

    /// Notes the build of a program that connects. Nothing is written here (`saveBuilds`).
    nonisolated func programSeen(_ program: ResolvedProcessIdentity, at time: Date) {
        guard program.signature.metadataValidatedAgainstRunningCode, let path = program.executablePath, let hash = program.codeDirectoryHash
        else { return }
        if builds.note(program: path, codeHash: hash, at: Int64(time.timeIntervalSince1970)) { onWork() }
    }
    /// Writes new builds that have waited long enough at `now`. The host calls it with its regular tick.
    public func saveBuilds(at now: Date) {
        let seconds = now.timeIntervalSince1970
        // No build waits this long, unless the clock was set back since.
        if let noted = builds.unsavedSince, Double(noted) > seconds + Self.buildSaveDelay { return saveBuilds(notedUpTo: noted) }
        saveBuilds(notedUpTo: Int64((seconds - Self.buildSaveDelay).rounded(.down)))
    }
    /// Writes every new build, for a host that stops.
    public func saveBuilds() { saveBuilds(notedUpTo: .max) }
    func saveBuilds(notedUpTo time: Int64) {
        do { try builds.saveBuildsNoted(upTo: time) } catch { Log.error(.statistics, "Program builds could not be saved", detail: "\(error)") }
    }

    /// What the viewer's programs, with those of the system accounts when `systemAccounts`, did for the first time
    /// (`TrafficHistory.newActivity`), with the updates seen in the same time.
    func newActivity(viewer: UInt32, systemAccounts: Bool = false, _ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity {
        guard (1...TrafficNewActivityQuery.maximumWindowSeconds).contains(query.windowSeconds), query.sinceUpdate != true || query.process != nil else {
            throw ServiceError.invalidConfiguration("Invalid new-activity query")
        }
        let history = try await settledStore()
        // The clock's time, not the history's, which stands still at the last connection.
        let now = max(nowSeconds, history.now)
        var since = max(now - query.windowSeconds, 0)
        if query.sinceUpdate == true, let program = query.process {
            guard let update = builds.updates(of: program).last else { throw ServiceError.invalidConfiguration("No update of this program was seen") }
            since = update.firstSeen
        }
        let local = LocalNetwork.builtIn
        let scope = UserScope.visible(to: viewer, systemAccounts: systemAccounts, in: history)
        let found = history.newActivity(scope: scope, since: since, program: query.process, suffixes: PublicSuffixList.bundled) { host in
            // A name without a dot and one of multicast DNS belong to the local network.
            // "::" and "0.0.0.0" stand for no address at all, which is no server.
            if host == "::" || host == "0.0.0.0" { return true }
            return IPAddressSyntax.isValid(host) ? local.isLocalTraffic(host) : !host.contains(".") || host.hasSuffix(".local")
        }
        var rows = found.programs.map { row($0, updates: updates(of: $0.program, since: since)) }
        rows += updatedOnly(history, scope, query.process, since: since, known: Set(rows.map(\.process)))
        return TrafficNewActivity(
            since: since, until: now, historyStart: found.historyStart, recording: await isRecording(),
            programs: Array(rows.prefix(TrafficNewActivity.maximumPrograms)), programCount: rows.count)
    }

    private func updates(of program: String, since: Int64) -> [Int64] { builds.updates(of: program).map(\.firstSeen).filter { $0 >= since } }

    /// Programs of `scope` with a new build and nothing else new.
    private func updatedOnly(_ history: TrafficHistory, _ scope: UserScope, _ only: String?, since: Int64, known: Set<String>) -> [ProgramActivityRow] {
        var filter = DestinationFilter()
        filter.seenSince = since
        filter.codeIdentity = only
        var first: [String: Int64] = [:]
        for pair in history.destinations(matching: filter, limit: Int.max, scope: scope) where !known.contains(pair.codeIdentity) {
            first[pair.codeIdentity] = min(first[pair.codeIdentity] ?? pair.firstSeen, pair.firstSeen)
        }
        return first.sorted { $0.key < $1.key }.compactMap { program, firstSeen in
            let times = updates(of: program, since: since)
            guard !times.isEmpty else { return nil }
            return ProgramActivityRow(
                process: program, kind: .updated, firstSeen: firstSeen, usualPerDay: 0, newServerCount: 0, newServers: [], updates: times)
        }
    }

    private func row(_ activity: ProgramActivity, updates: [Int64]) -> ProgramActivityRow {
        let kind: ProgramActivityRow.Kind =
            switch activity.kind {
            case .notable: .notable
            case .newProgram: .newProgram
            case .learning: .learning
            case .routine: .routine
            }
        let servers = activity.servers.prefix(ProgramActivityRow.maximumServers).map {
            NewServerRow(
                name: $0.name, firstSeen: $0.firstSeen, hosts: $0.hosts, connections: $0.counters.connections, allowed: $0.counters.allowed,
                denied: $0.counters.denied, bytesIn: $0.counters.bytesIn, bytesOut: $0.counters.bytesOut, newToUser: $0.newToUser)
        }
        return ProgramActivityRow(
            process: activity.program, kind: kind, firstSeen: activity.firstSeen, usualPerDay: activity.usualPerDay, newServerCount: activity.servers.count,
            newServers: Array(servers), updates: updates)
    }
}
