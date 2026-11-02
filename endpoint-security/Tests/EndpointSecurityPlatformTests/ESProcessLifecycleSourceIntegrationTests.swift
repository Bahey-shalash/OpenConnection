import Foundation
import EndpointSecurity
import SharedTestSupport
import Testing

@testable import EndpointSecurityPlatform

/// Asks the kernel for a real Endpoint Security client.
@Suite(.tags(.integration))
struct ESProcessLifecycleSourceIntegrationTests {
    @Test("without the entitlement the real client fails with a typed error and starts nothing")
    func withoutTheEntitlementTheRealClientFailsWithATypedError() {
        let source = ESProcessLifecycleSource()
        let error = #expect(throws: ProcessLifecycleSourceError.self) {
            try source.start { _ in Issue.record("no event can arrive without a client") }
        }
        // Which one depends on the run: not root, not entitled, or not approved. Never success.
        let allowed: [ProcessLifecycleSourceError] = [.notEntitled, .notPrivileged, .notPermitted]
        #expect(allowed.contains(error ?? .internalError), "\(String(describing: error))")
        source.stop()
    }
}
