import XCTest
import Foundation
import PolicyCore
@testable import PolicyService
import PolicyWire

/// What an internal error becomes in the `String?` slot of the new RPC replies, and how a client reads it back.
final class ServiceReplyErrorTests: XCTestCase {
    /// Pins invariants.md X13: every `ServiceError` against its wire string.
    func testEveryServiceErrorHasItsWireString() {
        let table: [(ServiceError, String)] = [
            (.stopped, "stopped"), (.unauthorized, "unauthorized"), (.flowIdentityConflict, "unauthorized"), (.stalePrompt, "stale-prompt"),
            (.invalidResponse, "invalid:Invalid response"), (.promptLimit, "invalid:Prompt limit reached"),
            (.revisionConflict(current: 42), "revision-conflict:42"), (.invalidConfiguration("Unknown rule"), "invalid:Unknown rule"),
            (.storageFailure, "storage-failure"), (.processStillRunning, "invalid:process-running"),
            (.identityChangePending, "invalid:identity-change-pending"), (.statisticsUnavailable(rollback: true), "invalid:statistics-rollback-detected"),
            (.statisticsUnavailable(rollback: false), "invalid:statistics-unavailable")
        ]
        for (error, wire) in table { XCTAssertEqual(ServiceReplyError.wire(for: error), wire, "\(error)") }
    }

    /// Pins invariants.md X13: policy, decoding and unknown errors; unknown errors reveal nothing.
    func testOtherErrorsAndTheCatchAll() throws {
        XCTAssertEqual(ServiceReplyError.wire(for: PolicyError.invalid("Bad port")), "invalid:" + PolicyError.invalid("Bad port").description)
        let decoding = try XCTUnwrap(
            { () -> (any Error)? in
                do {
                    _ = try JSONDecoder().decode(ConfigurationRevisions.self, from: Data("{}".utf8))
                    return nil
                } catch { return error }
            }())
        XCTAssertEqual(ServiceReplyError.wire(for: decoding), "invalid:Malformed request")
        XCTAssertEqual(ServiceReplyError.wire(for: CocoaError(.fileReadNoPermission)), "storage-failure")
        XCTAssertEqual(ServiceReplyError.wire(for: ConfigurationStoreError.malformedEnvelope), "storage-failure")
        XCTAssertEqual(ServiceReplyError.wire(for: ServiceReplyError.unavailable), "unavailable")
    }

    /// Pins invariants.md X13: the client-side parse of each code.
    func testClientParsesEveryCode() {
        let table: [(String, ServiceReplyError)] = [
            ("revision-conflict:7", .revisionConflict(current: 7)), ("revision-conflict:x", .other("revision-conflict:x")),
            ("revision-conflict", .other("revision-conflict")), ("revision-conflict:", .other("revision-conflict:")),
            ("invalid:Malformed request", .invalid("Malformed request")), ("invalid:a:b", .invalid("a:b")), ("unauthorized", .unauthorized),
            ("stopped", .stopped), ("stale-prompt", .stalePrompt), ("storage-failure", .storageFailure), ("unavailable", .unavailable),
            ("Provider flow rejected", .other("Provider flow rejected"))
        ]
        for (wire, parsed) in table {
            XCTAssertEqual(ServiceReplyError(wire: wire), parsed, wire)
            XCTAssertEqual(parsed.wire, wire)
        }
    }
}
