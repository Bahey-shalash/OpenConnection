import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// When the app that is responsible for a socket owner becomes the primary program of its flows.
struct ResponsibleAttributionTests {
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

    let webKit = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking"
    let safari = "/Applications/Safari.app/Contents/MacOS/Safari"

    @Test("the responsible app is promoted unless it is the owner itself or launchd, also when nobody knows its path")
    func promotionDecision() throws {
        let owner = try identity(token(pid: 200), webKit)
        let app = try identity(token(pid: 100), safari)
        #expect(ResponsibleAttribution.promoted(socketOwner: owner, responsible: app)?.subject.pid == 100)
        #expect(ResponsibleAttribution.promoted(socketOwner: owner, responsible: nil) == nil)
        #expect(ResponsibleAttribution.promoted(socketOwner: owner, responsible: owner) == nil, "itself")
        #expect(try ResponsibleAttribution.promoted(socketOwner: owner, responsible: identity(token(pid: 201), webKit)) == nil, "same executable")
        #expect(try ResponsibleAttribution.promoted(socketOwner: owner, responsible: identity(token(pid: 1), "/sbin/launchd")) == nil, "launchd")
        #expect(try ResponsibleAttribution.promoted(socketOwner: owner, responsible: identity(token(pid: 1), nil)) == nil, "launchd without a path")
        // Dropped before, which left the owner to be judged alone. They are unknown programs now.
        #expect(try ResponsibleAttribution.promoted(socketOwner: owner, responsible: identity(token(pid: 100), nil))?.subject.pid == 100, "no path")
        let relative = try identity(token(pid: 100), "relative/app")
        #expect(ResponsibleAttribution.promoted(socketOwner: owner, responsible: relative)?.subject.pid == 100, "relative path")
        #expect(try ResponsibleAttribution.promoted(socketOwner: identity(token(pid: 200), nil), responsible: app) == nil, "owner path unknown")
    }
}
