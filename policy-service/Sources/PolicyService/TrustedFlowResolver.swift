import Foundation
import Darwin
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire

public enum FlowResolutionError: Error, Equatable {
    case invalidRemoteAddress, missingAppAuditToken
}

/// Only an authenticated provider may create this input. Codable conformance is intentionally absent.
/// A future IPC endpoint must authenticate the sender before treating these bytes as OS facts.
public struct AuditFlowInput: Sendable {
    public let id: String
    public let sourceAppAuditToken: Data
    public let sourceProcessAuditToken: Data?
    public let direction: Direction
    public let transport: Transport
    public let protocolNumber: UInt8?
    public let remoteAddress: String
    public let remotePort: UInt16?
    public let localPort: UInt16?
    public let assertedHostname: String?
    public let timestamp: Date
    /// The provider session passes the service clock's time of the first admission (BUG-SVC-03).
    public init(
        id: String, sourceAppAuditToken: Data, sourceProcessAuditToken: Data? = nil, direction: Direction, transport: Transport, protocolNumber: UInt8? = nil,
        remoteAddress: String, remotePort: UInt16? = nil, localPort: UInt16? = nil, assertedHostname: String? = nil, timestamp: Date
    ) {
        self.id = id
        self.sourceAppAuditToken = sourceAppAuditToken
        self.sourceProcessAuditToken = sourceProcessAuditToken
        self.direction = direction
        self.transport = transport
        self.protocolNumber = protocolNumber
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.localPort = localPort
        self.assertedHostname = assertedHostname
        self.timestamp = timestamp
    }
}

public struct ResolvedFlow: Sendable {
    public var flow: Flow
    public let principal: AgentPrincipal
    public let primaryEvidence: ResolvedProcessIdentity
    public let helperEvidence: ResolvedProcessIdentity?
}

/// Turns a provider's audit tokens into the flow the coordinator decides on. The identity of each process comes from the injected
/// resolver (DIP-IDN-01); the daemon builds it on its code-signing adapter and clock, tests on `FakeCodeSigning`.
public struct TrustedFlowResolver: Sendable {
    private let identity: any ProcessIdentityResolving
    private let responsible: ResponsibleAttribution

    public init(identity: any ProcessIdentityResolving, responsible: ResponsibleAttribution) {
        self.identity = identity
        self.responsible = responsible
    }

    /// The live resolver and the kernel's responsibility record, for the defaults the client packages' tests rely on. The daemon builds
    /// its own from its composition root.
    public static let live = TrustedFlowResolver(identity: ProcessIdentityResolver.live, responsible: .kernel(resolver: ProcessIdentityResolver.live))

    /// No path, UID, signing claim, verified hostname or session is accepted from a UI caller.
    /// This resolves full audit tokens; signature trust stays unknown when it could not be checked. When the kernel gives no distinct helper, the
    /// responsible process (if any) becomes the primary program and the socket owner its helper.
    ///
    /// A process that cannot be identified is a flow like any other, from an unknown program. Refusing it here would leave it to the
    /// filter's fail mode, which allows: a program could get around every rule, Block Everything included, by deleting its own file.
    public func resolve(_ input: AuditFlowInput) throws -> ResolvedFlow {
        guard !input.sourceAppAuditToken.isEmpty else { throw FlowResolutionError.missingAppAuditToken }
        guard let remote = Self.canonicalAddress(input.remoteAddress) else { throw FlowResolutionError.invalidRemoteAddress }
        var primary = try identify(input.sourceAppAuditToken, at: input.timestamp)
        var helper: ResolvedProcessIdentity?
        // The socket owner's credentials decide user and session: the connection is made under its effective UID and audit session,
        // and the principal must match what the Network Extension reported. Only the program labels move to the responsible app.
        let owner = primary
        if let token = input.sourceProcessAuditToken, token != input.sourceAppAuditToken {
            helper = try identify(token, at: input.timestamp)
        } else if let responsible = ResponsibleAttribution.promoted(
            socketOwner: owner, responsible: responsible.responsible(forAuditToken: input.sourceAppAuditToken))
        {
            primary = responsible
            helper = owner
        }
        let session = "audit-session:\(owner.subject.auditSessionID)"
        var flow = Flow(
            id: input.id, process: Self.policyIdentity(primary), userID: owner.subject.effectiveUserID,
            direction: input.direction, transport: input.transport, remoteAddress: remote,
            remotePort: input.remotePort, timestamp: input.timestamp)
        flow.helper = helper.map(Self.policyIdentity)
        flow.localPort = input.localPort
        flow.protocolNumber = input.protocolNumber.map(UInt32.init)
        flow.assertedHostname = input.assertedHostname
        flow.verifiedHostnames = nil
        flow.loginSessionID = session
        return ResolvedFlow(
            flow: flow, principal: AgentPrincipal(userID: owner.subject.effectiveUserID, sessionID: session), primaryEvidence: primary, helperEvidence: helper)
    }

    /// Only a malformed token is refused.
    private func identify(_ token: Data, at time: Date) throws -> ResolvedProcessIdentity {
        do { return try identity.resolve(auditToken: token) } catch IdentityResolutionError.guestLookupFailed(let status) {
            let path = identity.lastKnownPath(auditToken: token)
            Log.notice(.filter, "A program could not be identified (\(status)); the rules decide by \(path == nil ? "no name" : "its last path")")
            return .unidentified(subject: try AuditProcessIdentity.inspectToken(token), executablePath: path, status: status, resolvedAt: time)
        }
    }
    private static func policyIdentity(_ identity: ResolvedProcessIdentity) -> ProcessIdentity {
        // One name per process instance, so that an answer given for one unknown program never fits another.
        let known = identity.executablePath.flatMap { $0.hasPrefix("/") ? $0 : nil }
        let path = known ?? "\(ProcessIdentity.unknownProgramPrefix)\(identity.subject.pid)-\(identity.subject.pidVersion)"
        let validated = identity.signature.metadataValidatedAgainstRunningCode
        // Anyone can write another developer's team into a signature Apple's certificates do not back, so that team is not passed on.
        let trusted: Bool? =
            switch identity.signature.developerTrust {
            case .trusted: true
            case .untrusted: false
            case .notEvaluated: nil
            }
        return ProcessIdentity(
            path: path,
            codeIdentifier: validated ? identity.codeIdentifier : nil,
            teamIdentifier: validated && trusted != false ? identity.teamIdentifier : nil,
            signatureTrusted: trusted, instanceID: identity.subject.instanceID)
    }
    private static func canonicalAddress(_ value: String) -> String? {
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if value.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
            guard inet_ntop(AF_INET, &ipv4, &output, socklen_t(output.count)) != nil else { return nil }
        } else if value.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
            guard inet_ntop(AF_INET6, &ipv6, &output, socklen_t(output.count)) != nil else { return nil }
        } else {
            return nil
        }
        return String(decoding: output.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
