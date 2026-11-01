import Testing
@testable import PolicyCore

struct ExecutableIdentifyingPropertyTests {
    @Test("a canonical key is valid and a bare or half written one is not")
    func canonicalKeyIsValidAndABareOrHalfWrittenOneIsNot() {
        #expect(ExecutableIdentifyingProperty.valid("path.private/tmp/*/tool"))
        #expect(!ExecutableIdentifyingProperty.valid("path."))
        #expect(!ExecutableIdentifyingProperty.valid("path.private/tmp/"))
        var pattern = IdentityPattern()
        pattern.identifyingProperty = "path.private/tmp/*/tool"
        #expect(ExecutableIdentifyingProperty.rank(pattern) == 1)
    }
}
