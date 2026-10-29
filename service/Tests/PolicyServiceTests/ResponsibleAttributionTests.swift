import XCTest
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire

final class ResponsibleAttributionTests: XCTestCase, @unchecked Sendable {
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

    func testPromotionDecision() throws {
        let owner = try identity(token(pid: 200), webKit)
        let app = try identity(token(pid: 100), safari)
        XCTAssertEqual(ResponsibleAttribution.promoted(socketOwner: owner, responsible: app)?.subject.pid, 100)
        XCTAssertNil(ResponsibleAttribution.promoted(socketOwner: owner, responsible: nil))
        XCTAssertNil(ResponsibleAttribution.promoted(socketOwner: owner, responsible: owner), "itself")
        XCTAssertNil(ResponsibleAttribution.promoted(socketOwner: owner, responsible: try identity(token(pid: 201), webKit)), "same executable")
        XCTAssertNil(ResponsibleAttribution.promoted(socketOwner: owner, responsible: try identity(token(pid: 1), "/sbin/launchd")), "launchd")
        XCTAssertNil(ResponsibleAttribution.promoted(socketOwner: owner, responsible: try identity(token(pid: 100), nil)), "no path")
        XCTAssertNil(ResponsibleAttribution.promoted(socketOwner: owner, responsible: try identity(token(pid: 100), "relative/app")), "relative path")
        XCTAssertNil(ResponsibleAttribution.promoted(socketOwner: try identity(token(pid: 200), nil), responsible: app), "owner path unknown")
    }

    func testResponsibleAppBecomesPrimaryAndSocketOwnerVia() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        let owner = try AuditProcessIdentity.resolveTrustedAuditToken(real)
        let appToken = token(pid: 4242, version: 3, euid: 0, asid: 7)
        let app = try identity(appToken, safari)
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: real, sourceProcessAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            remotePort: 443, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try resolve(input, lookup: { $0 == real ? app : nil })
        XCTAssertEqual(result.flow.process.path, safari)
        XCTAssertEqual(result.flow.process.instanceID, app.subject.instanceID)
        XCTAssertEqual(result.flow.helper?.path, owner.executablePath)
        XCTAssertEqual(result.flow.helper?.instanceID, owner.subject.instanceID)
        XCTAssertEqual(result.primaryEvidence.subject.pid, 4242)
        XCTAssertEqual(result.helperEvidence?.subject.pid, owner.subject.pid)
        // User and session stay the socket owner's, never the responsible app's (euid 0, asid 7 here).
        XCTAssertEqual(result.flow.userID, owner.subject.effectiveUserID)
        XCTAssertEqual(result.principal.userID, owner.subject.effectiveUserID)
        XCTAssertEqual(result.flow.loginSessionID, "audit-session:\(owner.subject.auditSessionID)")
        XCTAssertEqual(result.principal.sessionID, result.flow.loginSessionID)
    }

    func testViaRuleSemanticsAfterPromotion() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        let app = try identity(token(pid: 4242), safari)
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7", remotePort: 443,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let flow = try resolve(input, lookup: { _ in app }).flow
        XCTAssertNotNil(flow.helper)
        XCTAssertNotEqual(flow.process.path, flow.helper?.path)
    }

    func testNoResponsibleOrRejectedResponsibleKeepsFlowUnchanged() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: real, sourceProcessAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let plain = try resolve(input, lookup: { _ in nil })
        XCTAssertNil(plain.flow.helper)
        XCTAssertNil(plain.helperEvidence)
        let samePath = try identity(token(pid: 9), plain.flow.process.path)
        XCTAssertNil(try resolve(input, lookup: { _ in samePath }).flow.helper)
        let noPath = try identity(token(pid: 9), nil)
        let result = try resolve(input, lookup: { _ in noPath })
        XCTAssertNil(result.flow.helper)
        XCTAssertEqual(result.flow.process.path, plain.flow.process.path)
    }

    func testKernelSuppliedDistinctHelperTokenIsNotTouchedAndSkipsLookup() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        // A different, resolvable token: the parent process of the test runner via the live lookup, if available; otherwise skip.
        guard let parent = ResponsibleProcess.Environment.live.responsiblePID(getpid()), let other = ResponsibleProcess.Environment.live.auditToken(parent),
            other != real
        else { throw XCTSkip("no distinct resolvable token") }
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: other, sourceProcessAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try resolve(
            input,
            lookup: { _ in
                XCTFail("must not be consulted")
                return nil
            })
        XCTAssertEqual(result.flow.process.instanceID, result.primaryEvidence.subject.instanceID)
        XCTAssertEqual(result.primaryEvidence.subject.pid, parent)
        XCTAssertEqual(result.flow.helper?.instanceID, result.helperEvidence?.subject.instanceID)
    }

    /// End to end on the live adapters: the kernel's responsibility record for this test process, whatever runs it.
    func testLiveResolveNeverCrashesAndKeepsInvariants() throws {
        let real = try AuditProcessIdentity.currentProcessAuditToken()
        let input = AuditFlowInput(
            id: "f", sourceAppAuditToken: real, sourceProcessAuditToken: real, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let result = try TrustedFlowResolver.resolve(input)
        XCTAssertEqual(result.flow.userID, getuid())
        if let helper = result.flow.helper {
            XCTAssertNotEqual(helper.path, result.flow.process.path)
            XCTAssertEqual(result.helperEvidence?.subject.pid, getpid())
        } else {
            XCTAssertEqual(result.primaryEvidence.subject.pid, getpid())
        }
    }
}
