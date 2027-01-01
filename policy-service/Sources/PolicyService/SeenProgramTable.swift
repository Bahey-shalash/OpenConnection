import Foundation
import PolicyCore
import PolicyWire

/// How each program was recognised when it connected, for the app to name it in a rule (`SeenProgram`). In memory only: a program that has
/// not connected since the service started is not known, and a rule then names it by its path.
struct SeenProgramTable {
    private struct Entry {
        var program: SeenProgram
        var users: Set<UInt32>
    }
    static let maximum = 2_000
    private var entries: [String: Entry] = [:]
    private(set) var revision = UUID()

    /// Called for every new connection, so the usual case, a program seen like this before, changes nothing.
    mutating func note(_ flow: Flow) {
        note(flow.process, userID: flow.userID)
        if let helper = flow.helper { note(helper, userID: flow.userID) }
    }
    private mutating func note(_ process: ProcessIdentity, userID: UInt32) {
        // Nothing can name these again.
        guard !process.path.hasPrefix(ProcessIdentity.unknownProgramPrefix) else { return }
        let seen = SeenProgram(
            identity: ProcessIdentity(
                path: process.path, codeIdentifier: process.codeIdentifier, teamIdentifier: process.teamIdentifier, signatureTrusted: process.signatureTrusted))
        let old = entries[process.path]
        var entry = old ?? Entry(program: seen, users: [])
        entry.users.insert(userID)
        if entry.program.identity != seen.identity {
            entry.program.varies = true
            if seen.hasDeveloper { entry.program.identity = seen.identity }
        }
        guard old?.program != entry.program || old?.users != entry.users else { return }
        // A full table starts afresh, as after a restart.
        if old == nil, entries.count >= Self.maximum { entries = [:] }
        entries[process.path] = entry
        revision = UUID()
    }

    func answer(_ query: SeenProgramsQuery, for viewer: UInt32, systemAccounts: Bool) -> SeenProgramsReply {
        guard query.known != revision else { return SeenProgramsReply(revision: revision, programs: nil) }
        let programs = entries.values.filter { $0.users.contains(viewer) || systemAccounts && $0.users.contains(where: SystemAccounts.contains) }
        return SeenProgramsReply(revision: revision, programs: programs.map(\.program).sorted { $0.identity.path < $1.identity.path })
    }
}
