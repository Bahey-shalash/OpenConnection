import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// The exemption of the running service process, taken from its real audit token.
@Suite(.tags(.integration))
struct BlockAllExemptionsIntegrationTests {
    @Test("the exemptions include the running service and the configured pins")
    func openConnectionExemptionsIncludeTheRunningServiceAndTheConfiguredPins() throws {
        let exemptions = BlockAllExemptions.openConnection(
            agentTeam: "AAAAAAAAAA", agentBundleIdentifiers: ["local.openconnection.app", "local.openconnection.cli"], providerTeam: "AAAAAAAAAA",
            providerBundleIdentifier: "local.openconnection.filter")
        #expect(exemptions.identities.count == 2)
        #expect(exemptions.identities[0].codeIdentifiers == ["local.openconnection.app", "local.openconnection.cli"])
        #expect(exemptions.identities[1].codeIdentifiers == ["local.openconnection.filter"])
        let me = try #require(exemptions.service)
        #expect(me.pid == getpid())
        #expect(
            try exemptions.exempts(ProcessIdentity(path: "/anything", instanceID: InstanceToken.instanceID(AuditProcessIdentity.currentProcessAuditToken()))))
    }
}
