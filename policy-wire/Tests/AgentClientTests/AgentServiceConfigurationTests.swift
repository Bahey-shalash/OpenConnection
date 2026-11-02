import Foundation
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import AgentClient

/// The client's request deadline: default 5 seconds, valid above 0 and up to 60 seconds. A service name must be a plain name.
struct AgentServiceConfigurationTests {
    private func makePin() throws -> PeerCodePin { try .codeDirectoryHash(Data(repeating: 1, count: 20)) }

    /// Pins invariants.md X15: the default deadline is 5 seconds and the valid range is above 0 up to 60.
    @Test("the deadline defaults to five seconds")
    func deadlineDefaultsToFiveSeconds() throws {
        #expect(try AgentServiceConfiguration(serviceName: "local.service", peerPin: makePin()).timeoutSeconds == 5)
    }

    @Test("a deadline above zero and up to sixty seconds is kept", arguments: [0.001, 5, 60] as [Double])
    func validDeadlineIsKept(valid: Double) throws {
        #expect(try AgentServiceConfiguration(serviceName: "local.service", peerPin: makePin(), timeoutSeconds: valid).timeoutSeconds == valid)
    }

    @Test("a deadline of zero or less, over sixty seconds, infinite or not a number is refused", arguments: [0, -1, 60.001, 61, .infinity, .nan] as [Double])
    func invalidDeadlineIsRefused(invalid: Double) throws {
        let pin = try makePin()
        #expect(throws: AgentClientError.invalidConfiguration) {
            try AgentServiceConfiguration(serviceName: "local.service", peerPin: pin, timeoutSeconds: invalid)
        }
    }

    @Test("an empty service name or one with a space is refused", arguments: ["", "bad service"])
    func malformedServiceNameIsRefused(name: String) throws {
        let pin = try makePin()
        #expect(throws: (any Error).self) { try AgentServiceConfiguration(serviceName: name, peerPin: pin) }
    }

    @Test("a plain service name is accepted")
    func plainServiceNameIsAccepted() throws {
        let pin = try makePin()
        #expect(throws: Never.self) { try AgentServiceConfiguration(serviceName: "local.openconnection.service", peerPin: pin) }
    }
}
