import Foundation
import PolicyCore
import PolicyWire

/// How each program was recognised when it connected, for the app to name it in a rule (`SeenProgram`). In memory only, and for each user
/// by itself, so that nobody's programs push out another person's or change what is known of them.
struct SeenProgramTable {
    private struct Entry {
        var program: SeenProgram
        /// Counts up with every connection, to find the ones that did not connect for longest.
        var last: UInt64
    }
    static let maximumPerUser = 2_000
    private var users: [UInt32: [String: Entry]] = [:]
    private var notes: UInt64 = 0
    private(set) var revision = UUID()

    /// Called for every new connection, so the usual case, a program seen like this before, costs two lookups.
    mutating func note(_ flow: Flow) {
        note(flow.process, userID: flow.userID)
        if let helper = flow.helper { note(helper, userID: flow.userID) }
    }
    private mutating func note(_ process: ProcessIdentity, userID: UInt32) {
        // Nothing can name these again.
        guard !process.path.hasPrefix(ProcessIdentity.unknownProgramPrefix) else { return }
        notes += 1
        let seen = SeenProgram(
            identity: ProcessIdentity(
                path: process.path, codeIdentifier: process.codeIdentifier, teamIdentifier: process.teamIdentifier, signatureTrusted: process.signatureTrusted))
        let old = users[userID]?[process.path]?.program
        let program = old.map { Self.both($0, seen) } ?? seen
        users[userID, default: [:]][process.path] = Entry(program: program, last: notes)
        guard old != program else { return }
        if old == nil { makeRoom(for: userID) }
        revision = UUID()
    }
    /// Of a program that was seen in two ways the developer's signature is kept, the later one of two.
    private static func both(_ old: SeenProgram, _ new: SeenProgram) -> SeenProgram {
        guard old.identity != new.identity || new.varies == true else { return old }
        return SeenProgram(identity: new.hasDeveloper ? new.identity : old.identity, varies: true)
    }
    /// A tenth at once, so that a full table is not searched at every connection. What is known to vary goes last: seen again, it would look settled.
    private mutating func makeRoom(for userID: UInt32) {
        guard var mine = users[userID], mine.count > Self.maximumPerUser else { return }
        let oldest = mine.sorted { ($0.value.program.varies == true ? 1 : 0, $0.value.last) < ($1.value.program.varies == true ? 1 : 0, $1.value.last) }
        for (path, _) in oldest.prefix(Self.maximumPerUser / 10) { mine[path] = nil }
        users[userID] = mine
    }

    func answer(_ query: SeenProgramsQuery, for viewer: UInt32, systemAccounts: Bool) -> SeenProgramsReply {
        guard query.known != revision else { return SeenProgramsReply(revision: revision, programs: nil) }
        var programs = users[viewer]?.mapValues(\.program) ?? [:]
        if systemAccounts {
            for user in users.keys.sorted() where user != viewer && SystemAccounts.contains(user) {
                programs.merge(users[user]?.mapValues(\.program) ?? [:], uniquingKeysWith: Self.both)
            }
        }
        return SeenProgramsReply(revision: revision, programs: programs.values.sorted { $0.identity.path < $1.identity.path })
    }
}
