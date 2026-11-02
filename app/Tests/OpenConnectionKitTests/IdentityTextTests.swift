import ProcessIdentityBoundary
import Testing
@testable import OpenConnectionKit

struct IdentityTextTests {
    /// BUG-IDN-01: every signature kind has its own text. A signature that could not be checked is not shown as "Developer".
    @Test("every signature kind has its own text")
    func everySignatureKindHasItsOwnText() {
        let kinds: [SignatureKind] = [.unsigned, .adHoc, .apple, .developer, .otherAnchor, .invalid, .unknown]
        let texts = kinds.map(IdentityText.kind)
        #expect(Set(texts).count == kinds.count, "\(texts)")
        #expect(IdentityText.kind(.unknown) == "Signature could not be checked")
        #expect(IdentityText.kind(.unknown) != IdentityText.kind(.developer))
        #expect(IdentityText.kind(.invalid) != IdentityText.kind(.developer))
    }
}
