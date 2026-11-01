import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// The real Security check of a bundle: an unsigned one is refused.
@Suite(.tags(.integration))
struct SecurityBundleVerifierIntegrationTests {
    private let scratch = ScratchFolder("updater-verifier")

    @Test("the real verifier refuses an unsigned bundle before any requirement")
    func refusesAnUnsignedBundleBeforeAnyRequirement() throws {
        let running = Fixture.makeApp(in: try scratch.directory(), version: "1.0", build: 10)
        let error = #expect(throws: UpdateError.self) { try SecurityBundleVerifier.requireSigner(of: running, requirement: "anchor apple generic") }
        guard case .codeSignatureInvalid = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
    }

    @Test("the real verifier refuses an unsigned candidate")
    func refusesAnUnsignedCandidate() throws {
        let running = Fixture.makeApp(in: try scratch.directory(), version: "1.0", build: 10)
        let error = #expect(throws: UpdateError.self) { try SecurityBundleVerifier().verify(candidate: running, runningApp: running) }
        switch try #require(error) {
        case .codeSignatureInvalid, .teamIDMismatch: break
        case let other: Issue.record("\(other)")
        }
    }
}
