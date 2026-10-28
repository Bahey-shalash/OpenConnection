import XCTest
import PolicyService
import ProcessIdentityBoundary
@testable import AgentClient

/// The client's request deadline: default 5 seconds, valid above 0 and up to 60 seconds.
final class AgentServiceConfigurationTests: XCTestCase {
    private func makePin() throws -> PeerCodePin { try .codeDirectoryHash(Data(repeating: 1, count: 20)) }

    /// Pins invariants.md X15: the default deadline is 5 seconds and the valid range is above 0 up to 60.
    func testTheDeadlineDefaultsToFiveSecondsAndMustBeAboveZeroUpToSixty() throws {
        let pin = try makePin()
        XCTAssertEqual(try AgentServiceConfiguration(serviceName: "local.service", peerPin: pin).timeoutSeconds, 5)
        for valid in [0.001, 5, 60] as [Double] {
            XCTAssertEqual(try AgentServiceConfiguration(serviceName: "local.service", peerPin: pin, timeoutSeconds: valid).timeoutSeconds, valid)
        }
        for invalid in [0, -1, 60.001, 61, .infinity, .nan] as [Double] {
            XCTAssertThrowsError(try AgentServiceConfiguration(serviceName: "local.service", peerPin: pin, timeoutSeconds: invalid), "\(invalid)") {
                XCTAssertEqual($0 as? AgentClientError, .invalidConfiguration)
            }
        }
    }
}
