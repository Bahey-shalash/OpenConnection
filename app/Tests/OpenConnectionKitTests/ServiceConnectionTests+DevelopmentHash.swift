import Testing

@testable import OpenConnectionKit

/// The exact development code hash: a text that is not 40 hexadecimal digits is rejected, never a crash.
extension ServiceConnectionTests {
    private func configured(hash: String) -> Bool {
        let s = ServiceConnection()
        s.serviceName = "local.openconnection.policy"
        s.useExactDevelopmentHash = true
        s.developmentHash = hash
        return s.configured
    }

    /// 40 UTF-8 bytes can be an odd number of characters: 36 letters and one 4-byte emoji are 37 characters, which stepped past the end.
    @Test("a hash with non-ASCII characters is rejected")
    func hashWithNonASCIICharactersIsRejected() {
        #expect(!configured(hash: String(repeating: "a", count: 36) + "🔒"))
        #expect(!configured(hash: String(repeating: "é", count: 20)))
        #expect(!configured(hash: String(repeating: "a", count: 38) + "é"))
    }

    @Test("only hexadecimal digits are accepted")
    func onlyHexadecimalDigitsAreAccepted() {
        #expect(configured(hash: String(repeating: "aB", count: 20)))
        #expect(configured(hash: "  " + String(repeating: "09", count: 20) + "\n"))
        #expect(!configured(hash: "+" + String(repeating: "a", count: 39)), "a sign is not a digit")
        #expect(!configured(hash: String(repeating: "ab", count: 19)))
    }
}
