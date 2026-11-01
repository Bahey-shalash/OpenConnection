import Foundation
import PortsTestSupport
import ProcessIdentityTestSupport
import Security
import Testing

@testable import ProcessIdentityBoundary

/// The contract suite for the fake, so it cannot drift from Security (the live adapter runs the same contract in
/// `SecurityCodeSigningIntegrationTests`). The fake then scripts the processes a real run cannot produce (TST-IDN-02).
struct FakeCodeSigningTests {
    private let token = AuditTokenFixtures.synthetic(pid: 4242)

    @Test(
        "the fake meets the code-signing contract for every kind of code",
        arguments: [
            FakeCode.apple(identifier: "com.apple.fake"), .developer(identifier: "org.example.fake", team: "ABCDE12345"),
            .otherAnchor(identifier: "org.example.other"), .adHoc(identifier: "adhoc-fake"), .unsigned(path: "/fake/unsigned"),
            .apple(identifier: "com.apple.broken").failing(with: errSecCSSignatureFailed)
        ])
    func fakeMeetsTheCodeSigningContract(code: FakeCode) {
        let fake = FakeCodeSigning()
        fake.register(code, auditToken: token)
        #expect(throws: Never.self, "\(code.identifier ?? "unsigned")") { try CodeSigningContract.verify(fake, auditToken: token) }
    }
}
