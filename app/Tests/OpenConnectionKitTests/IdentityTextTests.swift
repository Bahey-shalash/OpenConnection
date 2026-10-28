import ProcessIdentityBoundary
import XCTest

@testable import OpenConnectionKit

final class IdentityTextTests: XCTestCase {
    /// BUG-IDN-01: every signature kind has its own text. A signature that could not be checked is not shown as "Developer".
    func testEverySignatureKindHasItsOwnText() {
        let kinds: [SignatureKind] = [.unsigned, .adHoc, .apple, .developer, .otherAnchor, .invalid, .unknown]
        let texts = kinds.map(IdentityText.kind)
        XCTAssertEqual(Set(texts).count, kinds.count, "\(texts)")
        XCTAssertEqual(IdentityText.kind(.unknown), "Signature could not be checked")
        XCTAssertNotEqual(IdentityText.kind(.unknown), IdentityText.kind(.developer))
        XCTAssertNotEqual(IdentityText.kind(.invalid), IdentityText.kind(.developer))
    }
}
