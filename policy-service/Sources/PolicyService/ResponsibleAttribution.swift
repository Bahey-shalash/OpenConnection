import Foundation
import ProcessIdentityBoundary
import PolicyWire

/// Decides who is the primary program and who is the "via" helper when the kernel reports one token for both
/// (WebKit networking, ssh spawned by an editor, XPC services): the responsible app becomes primary, the socket owner the helper.
public struct ResponsibleAttribution: Sendable {
    public typealias Lookup = @Sendable (Data) -> ResolvedProcessIdentity?
    private let lookup: Lookup

    /// Answers from `lookup`: the identity of the process responsible for the one the token names, or nil.
    public init(lookup: @escaping Lookup) { self.lookup = lookup }

    /// The kernel's responsibility record, with `resolver` deciding the identity of the responsible process.
    public static func kernel(resolver: any ProcessIdentityResolving) -> ResponsibleAttribution {
        let environment = ResponsibleProcess.Environment.kernel(resolver: resolver)
        return ResponsibleAttribution { ResponsibleProcess.identity(forAuditToken: $0, environment: environment) }
    }

    /// Never promotes anyone. For tests that feed the test runner's own token through a live resolver: the runner's responsible
    /// process (Xcode, a terminal) would otherwise become the primary program.
    public static let disabled = ResponsibleAttribution { _ in nil }

    func responsible(forAuditToken token: Data) -> ResolvedProcessIdentity? { lookup(token) }

    /// The responsible identity worth promoting, or nil. Rejects the socket owner itself (pid or instance) and any process
    /// running the same executable; both would only relabel a flow as "X via X". A responsible without a usable absolute path is
    /// promoted too, as an unknown program (`TrustedFlowResolver`): without it, a program that deleted its own file could have
    /// Apple's curl speak for it, and only the rules for curl would be asked.
    static func promoted(socketOwner: ResolvedProcessIdentity, responsible: ResolvedProcessIdentity?) -> ResolvedProcessIdentity? {
        guard let responsible, responsible.subject.pid > 1, responsible.subject.pid != socketOwner.subject.pid,
            responsible.subject.instanceID != socketOwner.subject.instanceID,
            let ownerPath = socketOwner.executablePath, responsible.executablePath != ownerPath
        else { return nil }
        return responsible
    }
}
