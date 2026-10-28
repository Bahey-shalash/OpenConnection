import XCTest
@testable import OpenConnectionKit

/// The exact development code hash: a text that is not 40 hexadecimal digits is rejected, never a crash.
@MainActor final class ServiceConnectionHashTests: XCTestCase {
    private func configured(hash: String) -> Bool {
        let s = ServiceConnection()
        s.serviceName = "local.openconnection.policy"
        s.useExactDevelopmentHash = true
        s.developmentHash = hash
        return s.configured
    }

    /// 40 UTF-8 bytes can be an odd number of characters: 36 letters and one 4-byte emoji are 37 characters, which stepped past the end.
    func testAHashWithNonASCIICharactersIsRejected() {
        XCTAssertFalse(configured(hash: String(repeating: "a", count: 36) + "🔒"))
        XCTAssertFalse(configured(hash: String(repeating: "é", count: 20)))
        XCTAssertFalse(configured(hash: String(repeating: "a", count: 38) + "é"))
    }

    func testOnlyHexadecimalDigitsAreAccepted() {
        XCTAssertTrue(configured(hash: String(repeating: "aB", count: 20)))
        XCTAssertTrue(configured(hash: "  " + String(repeating: "09", count: 20) + "\n"))
        XCTAssertFalse(configured(hash: "+" + String(repeating: "a", count: 39)), "a sign is not a digit")
        XCTAssertFalse(configured(hash: String(repeating: "ab", count: 19)))
    }
}
