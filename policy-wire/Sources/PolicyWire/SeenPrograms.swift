import Foundation
import PolicyCore

/// How the service recognised a program when it connected: what the rules are compared with. The signature in the file may say more, because
/// the service passes on only what it could check against the running program. A rule that names a program by its signature can match only
/// what was seen here.
public struct SeenProgram: Codable, Equatable, Sendable {
    /// Without the process instance. The developer's signature when it was ever seen with one.
    public var identity: ProcessIdentity
    /// It was also seen without this signature or with another one, so no rule by signature holds all of it. nil for no.
    public var varies: Bool?
    public init(identity: ProcessIdentity, varies: Bool? = nil) {
        self.identity = identity
        self.varies = varies
    }
    /// Whether a developer vouches for it, with a certificate from Apple: what a rule by signature asks for.
    public var hasDeveloper: Bool { identity.codeIdentifier != nil && identity.teamIdentifier != nil && identity.signatureTrusted == true }
}

/// Asks for the programs the caller's connections came from since the service started.
public struct SeenProgramsQuery: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    /// The revision the caller has already.
    public var known: UUID?
    public init(known: UUID? = nil) { self.known = known }
}
public struct SeenProgramsReply: Codable, Equatable, Sendable {
    /// Changes when a program is seen for the first time or in another way.
    public var revision: UUID
    /// nil when the caller has this revision.
    public var programs: [SeenProgram]?
    public init(revision: UUID, programs: [SeenProgram]?) {
        self.revision = revision
        self.programs = programs
    }
}
