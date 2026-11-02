import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// What an internal error becomes in the `String?` slot of the new RPC replies, and how a client reads it back.
struct ServiceReplyErrorTests {
    /// Pins invariants.md X13: every `ServiceError` against its wire string.
    @Test(
        "a service error has its wire string",
        arguments: [
            (ServiceError.stopped, "stopped"), (.unauthorized, "unauthorized"), (.flowIdentityConflict, "unauthorized"), (.stalePrompt, "stale-prompt"),
            (.invalidResponse, "invalid:Invalid response"), (.promptLimit, "invalid:Prompt limit reached"),
            (.revisionConflict(current: 42), "revision-conflict:42"), (.invalidConfiguration("Unknown rule"), "invalid:Unknown rule"),
            (.storageFailure, "storage-failure"), (.processStillRunning, "invalid:process-running"),
            (.identityChangePending, "invalid:identity-change-pending"), (.statisticsUnavailable(rollback: true), "invalid:statistics-rollback-detected"),
            (.statisticsUnavailable(rollback: false), "invalid:statistics-unavailable")
        ])
    func everyServiceErrorHasItsWireString(error: ServiceError, wire: String) {
        #expect(ServiceReplyError.wire(for: error) == wire, "\(error)")
    }

    /// Pins invariants.md X13: policy, decoding and unknown errors; unknown errors reveal nothing.
    @Test("policy, decoding and unknown errors map to their wire strings and reveal nothing")
    func otherErrorsAndTheCatchAll() throws {
        #expect(ServiceReplyError.wire(for: PolicyError.invalid("Bad port")) == ("invalid:" + PolicyError.invalid("Bad port").description))
        let decoding = try #require(
            { () -> (any Error)? in
                do {
                    _ = try JSONDecoder().decode(ConfigurationRevisions.self, from: Data("{}".utf8))
                    return nil
                } catch { return error }
            }())
        #expect(ServiceReplyError.wire(for: decoding) == "invalid:Malformed request")
        #expect(ServiceReplyError.wire(for: CocoaError(.fileReadNoPermission)) == "storage-failure")
        #expect(ServiceReplyError.wire(for: ConfigurationStoreError.malformedEnvelope) == "storage-failure")
        #expect(ServiceReplyError.wire(for: ServiceReplyError.unavailable) == "unavailable")
    }

    /// Pins invariants.md X13: the client-side parse of each code.
    @Test(
        "a client parses a code",
        arguments: [
            ("revision-conflict:7", ServiceReplyError.revisionConflict(current: 7)), ("revision-conflict:x", .other("revision-conflict:x")),
            ("revision-conflict", .other("revision-conflict")), ("revision-conflict:", .other("revision-conflict:")),
            ("invalid:Malformed request", .invalid("Malformed request")), ("invalid:a:b", .invalid("a:b")), ("unauthorized", .unauthorized),
            ("stopped", .stopped), ("stale-prompt", .stalePrompt), ("storage-failure", .storageFailure), ("unavailable", .unavailable),
            ("Provider flow rejected", .other("Provider flow rejected"))
        ])
    func clientParsesEveryCode(wire: String, parsed: ServiceReplyError) {
        #expect(ServiceReplyError(wire: wire) == parsed, "\(wire)")
        #expect(parsed.wire == wire)
    }
}
