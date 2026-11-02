import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// Reads the real code signature of a system program through Security, so it needs the machine's own `/bin/ls`.
@Suite(.tags(.integration))
struct CodeSignatureInfoIntegrationTests {
    @Test("the code signature of a system program is Apple's")
    func codeSignatureOfASystemProgramIsApple() {
        let ls = CodeSignatureInfo.read(path: "/bin/ls")
        #expect(ls?.identifier == "com.apple.ls")
        #expect(ls?.signerDescription == "Apple (part of macOS)")
        #expect(CodeSignatureInfo.read(path: "/no/such/program") == nil)
    }
}
