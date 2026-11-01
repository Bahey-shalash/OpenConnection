import Testing
import Foundation
import PolicyWire
import PolicyWireTestSupport
import SharedTestSupport

/// Golden payload of the Endpoint Security extension's role (`LifecycleRPC`). The listener's limits are tested in PolicyService.
struct LifecycleWireGoldenTests {
    private typealias F = WireGoldenFixtures

    /// Pins invariants.md X43 and CC-SVC-06: the lifecycle batch travels in `WireCoding`.
    @Test("the lifecycle batch matches its golden")
    func batchGolden() throws {
        let batch = ProcessLifecycleBatch(
            events: [
                ProcessLifecycleEvent(
                    kind: .exec, auditToken: F.auditToken, path: "/usr/bin/curl", signingID: "com.apple.curl", teamID: nil, cdHash: F.cdHash,
                    isPlatformBinary: true, codeSigningFlags: 0x2600_0001, sequence: 9),
                ProcessLifecycleEvent(kind: .exit, auditToken: F.auditToken, exitStatus: 256, sequence: 10)
            ], droppedEvents: 2)
        try GoldenFile.expectCodable(
            batch, "LifecycleRPC", "ProcessLifecycleBatch.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
        #expect(ProcessLifecycleBatch.maximumEvents == 512)
    }
}
