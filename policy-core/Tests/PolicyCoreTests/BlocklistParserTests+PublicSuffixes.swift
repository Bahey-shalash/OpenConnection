import Foundation
import Testing
@testable import PolicyCore

extension BlocklistParserTests {
    /// A line for `co.uk` would block every British site; a list never means that.
    @Test("a line that names a public suffix is refused in every form, and counted")
    func aPublicSuffixIsRefused() throws {
        let text = """
            co.uk
            *.co.uk
            ||co.uk^
            @@||co.uk^
            0.0.0.0 co.uk ads.co.uk
            0.0.0.0 bad..name co.uk more.example
            tracker.co.uk
            """
        let result = try BlocklistParser.parse(Data(text.utf8), isPublicSuffix: { $0 == "co.uk" })
        #expect(result.domains == ["ads.co.uk", "more.example", "tracker.co.uk"])
        #expect(result.exceptionDomains.isEmpty, "an exception for it would unblock everything under it")
        #expect(result.rejectedLineNumbers == [1, 2, 3, 4, 5, 6])
        #expect(result.publicSuffixCount == 6)
    }
}
