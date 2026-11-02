import Testing

@testable import OpenConnectionKit

/// The notice after an import: what was added and what was skipped.
struct ImportNoticeTests {
    @Test("an import notice says what was added and skipped", .shippedCatalogue())
    func importNoticeSaysWhatWasAddedAndSkipped() {
        #expect(ImportNotice.text(imported: 12, rejected: 0) == "Imported 12 entries.")
        #expect(ImportNotice.text(imported: 1, rejected: 0) == "Imported 1 entry.")
        #expect(ImportNotice.text(imported: 12, rejected: 3) == "Imported 12 entries; skipped 3 invalid lines.")
        #expect(ImportNotice.text(imported: 12, rejected: 1) == "Imported 12 entries; skipped 1 invalid line.")
    }
}
