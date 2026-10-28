import Foundation
import Darwin
import PolicyCore
import ProcessIdentityBoundary

public enum FlowResolutionError: Error, Equatable {
    case missingExecutablePath, invalidRemoteAddress, missingAppAuditToken
}

/// Only an authenticated provider may create this input. Codable conformance is intentionally absent.
/// A future IPC endpoint must authenticate the sender before treating these bytes as OS facts.
public struct AuditFlowInput: Sendable {
    public let id: String
    public let sourceAppAuditToken: Data
    public let sourceProcessAuditToken: Data?
    public let direction: Direction
    public let transport: Transport
    public let remoteAddress: String
    public let remotePort: UInt16?
    public let assertedHostname: String?
    public let timestamp: Date
    public init(
        id: String, sourceAppAuditToken: Data, sourceProcessAuditToken: Data? = nil, direction: Direction, transport: Transport, remoteAddress: String,
        remotePort: UInt16? = nil, assertedHostname: String? = nil, timestamp: Date = Date()
    ) {
        self.id = id
        self.sourceAppAuditToken = sourceAppAuditToken
        self.sourceProcessAuditToken = sourceProcessAuditToken
        self.direction = direction
        self.transport = transport
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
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

public enum TrustedFlowResolver {
    /// No path, UID, signing claim, verified hostname or session is accepted from a UI caller.
    /// This resolves full audit tokens and preserves signature trust as unknown.
    public static func resolve(_ input: AuditFlowInput) throws -> ResolvedFlow { try resolve(input, responsibleLookup: ResponsibleAttribution.live) }
    /// When the kernel gives no distinct helper, the responsible process (if any) becomes the primary program and the socket owner its helper.
    static func resolve(_ input: AuditFlowInput, responsibleLookup: ResponsibleAttribution.Lookup) throws -> ResolvedFlow {
        guard !input.sourceAppAuditToken.isEmpty else { throw FlowResolutionError.missingAppAuditToken }
        guard let remote = canonicalAddress(input.remoteAddress) else { throw FlowResolutionError.invalidRemoteAddress }
        var primary = try AuditProcessIdentity.resolveTrustedAuditToken(input.sourceAppAuditToken)
        var helper: ResolvedProcessIdentity?
        // The socket owner's credentials decide user and session: the connection is made under its effective UID and audit session,
        // and the principal must match what the Network Extension reported. Only the program labels move to the responsible app.
        let owner = primary
        if let token = input.sourceProcessAuditToken, token != input.sourceAppAuditToken {
            helper = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        } else if let responsible = ResponsibleAttribution.promoted(socketOwner: owner, responsible: responsibleLookup(input.sourceAppAuditToken)),
            (try? policyIdentity(responsible)) != nil
        {
            primary = responsible
            helper = owner
        }
        let session = "audit-session:\(owner.subject.auditSessionID)"
        var flow = Flow(
            id: input.id, process: try policyIdentity(primary), userID: owner.subject.effectiveUserID,
            direction: input.direction, transport: input.transport, remoteAddress: remote,
            remotePort: input.remotePort, timestamp: input.timestamp)
        flow.helper = try helper.map(policyIdentity)
        flow.assertedHostname = input.assertedHostname
        flow.verifiedHostnames = nil
        flow.loginSessionID = session
        return ResolvedFlow(
            flow: flow, principal: AgentPrincipal(userID: owner.subject.effectiveUserID, sessionID: session), primaryEvidence: primary, helperEvidence: helper)
    }

    private static func policyIdentity(_ identity: ResolvedProcessIdentity) throws -> ProcessIdentity {
        guard let path = identity.executablePath, path.hasPrefix("/"), !path.isEmpty else { throw FlowResolutionError.missingExecutablePath }
        let validated = identity.signature.metadataValidatedAgainstRunningCode
        return ProcessIdentity(
            path: path,
            codeIdentifier: validated ? identity.codeIdentifier : nil,
            teamIdentifier: validated ? identity.teamIdentifier : nil,
            signatureTrusted: nil, instanceID: identity.subject.instanceID)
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
