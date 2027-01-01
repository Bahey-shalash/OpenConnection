import Foundation
import PolicyCore
import PolicyWire
import PolicyServiceTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// The responsibility lookup on the live identity resolver and this process's real audit token.
@Suite(.tags(.integration))
struct ResponsibleAttributionIntegrationTests {
    /// Fixture token in audit_token_t word order (auid, euid, egid, ruid, rgid, pid, asid, pidversion).
    func token(pid: Int32, version: UInt32 = 1, euid: UInt32 = 501, asid: UInt32 = 100008) -> Data {
        [euid, euid, 20, euid, 20, UInt32(pid), asid, version].withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// The identity types have no public memberwise initializer (only the resolver makes them); fixtures decode from their Codable form.
    func identity(_ token: Data, _ path: String?) throws -> ResolvedProcessIdentity {
        let s = try AuditProcessIdentity.inspectToken(token)
        var json: [String: Any] = [
            "subject": [
                "pid": s.pid, "pidVersion": s.pidVersion, "effectiveUserID": s.effectiveUserID, "realUserID": s.realUserID, "auditUserID": s.auditUserID,
                "auditSessionID": s.auditSessionID, "instanceID": s.instanceID
            ],
            "signature": [
                "validity": "unknown", "validationStatus": 0, "developerTrust": "notEvaluated", "metadataStatus": 0,
                "metadataValidatedAgainstRunningCode": false
            ],
            "resolvedAt": 0, "limitations": [String]()
        ]
        if let path { json["executablePath"] = path }
        return try JSONDecoder().decode(ResolvedProcessIdentity.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// The live identity resolver with a scripted responsibility lookup.
    func resolve(_ input: AuditFlowInput, lookup: @escaping ResponsibleAttribution.Lookup) throws -> ResolvedFlow {
        try TrustedFlowResolver(identity: ProcessIdentityResolver.live, responsible: ResponsibleAttribution(lookup: lookup)).resolve(input)
    }

    let webKit = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking"
    let safari = "/Applications/Safari.app/Contents/MacOS/Safari"

    @Test("responsible app becomes primary and socket owner via")
    func responsibleAppBecomesPrimaryAndSocketOwnerVia() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        let owner = try AuditProcessIdentity.resolveTrustedAuditToken(real)
        let appToken = token(pid: 4242, version: 3, euid: 0, asid: 7)
        let app = try identity(appToken, safari)
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: real, sourceProcessAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            remotePort: 443, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try resolve(input, lookup: { $0 == real ? app : nil })
        #expect(result.flow.process.path == safari)
        #expect(result.flow.process.instanceID == app.subject.instanceID)
        #expect(result.flow.helper?.path == owner.executablePath)
        #expect(result.flow.helper?.instanceID == owner.subject.instanceID)
        #expect(result.primaryEvidence.subject.pid == 4242)
        #expect(result.helperEvidence?.subject.pid == owner.subject.pid)
        // User and session stay the socket owner's, never the responsible app's (euid 0, asid 7 here).
        #expect(result.flow.userID == owner.subject.effectiveUserID)
        #expect(result.principal.userID == owner.subject.effectiveUserID)
        #expect(result.flow.loginSessionID == "audit-session:\(owner.subject.auditSessionID)")
        #expect(result.principal.sessionID == result.flow.loginSessionID)
    }

    @Test("via rule semantics after promotion")
    func viaRuleSemanticsAfterPromotion() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        let app = try identity(token(pid: 4242), safari)
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7", remotePort: 443,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let flow = try resolve(input, lookup: { _ in app }).flow
        #expect(flow.helper != nil)
        #expect(flow.process.path != flow.helper?.path)
    }

    @Test("no responsible or rejected responsible keeps flow unchanged")
    func noResponsibleOrRejectedResponsibleKeepsFlowUnchanged() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: real, sourceProcessAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let plain = try resolve(input, lookup: { _ in nil })
        #expect(plain.flow.helper == nil)
        #expect(plain.helperEvidence == nil)
        let samePath = try identity(token(pid: 9), plain.flow.process.path)
        #expect(try resolve(input, lookup: { _ in samePath }).flow.helper == nil)
        let launchd = try identity(token(pid: 1), nil)
        let result = try resolve(input, lookup: { _ in launchd })
        #expect(result.flow.helper == nil)
        #expect(result.flow.process.path == plain.flow.process.path)
        // Dropped before, so the tool a nameless program started was judged alone.
        let unnamed = try identity(token(pid: 9), nil)
        let unknown = try resolve(input, lookup: { _ in unnamed })
        #expect(unknown.flow.process.path == "/Unknown Program 9-1")
        #expect(unknown.flow.helper?.path == plain.flow.process.path)
    }

    @Test("kernel supplied distinct helper token is not touched and skips lookup")
    func kernelSuppliedDistinctHelperTokenIsNotTouchedAndSkipsLookup() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        // A different, resolvable token: the parent process of the test runner via the live lookup, if available; otherwise skip.
        guard let parent = ResponsibleProcess.Environment.live.responsiblePID(getpid()), let other = ResponsibleProcess.Environment.live.auditToken(parent),
            other != real
        else { try Test.cancel("no distinct resolvable token") }
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: other, sourceProcessAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try resolve(
            input,
            lookup: { _ in
                Issue.record("must not be consulted")
                return nil
            })
        #expect(result.flow.process.instanceID == result.primaryEvidence.subject.instanceID)
        #expect(result.primaryEvidence.subject.pid == parent)
        #expect(result.flow.helper?.instanceID == result.helperEvidence?.subject.instanceID)
    }

    /// End to end on the live adapters: the kernel's responsibility record for this test process, whatever runs it.
    @Test("a live resolve keeps its invariants")
    func liveResolveNeverCrashesAndKeepsInvariants() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: real, sourceProcessAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try TrustedFlowResolver.resolve(input)
        #expect(result.flow.userID == getuid())
        if let helper = result.flow.helper {
            #expect(helper.path != result.flow.process.path)
            #expect(result.helperEvidence?.subject.pid == getpid())
        } else {
            #expect(result.primaryEvidence.subject.pid == getpid())
        }
    }
}
