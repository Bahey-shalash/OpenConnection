import Foundation
import Testing
@testable import OpenConnectionKit

/// What the app says about the work of others that it ships.
struct CreditTests {
    /// Every folder that ships data of others keeps a record of its source next to it. Each of them needs a line in the acknowledgments.
    @Test(
        "everything shipped from others is credited with its licence",
        arguments: [("traffic-stats/Sources/TrafficStats/Resources/public_suffix_list.source.json", "MPL 2.0"), ("geo-lookup/Data/SOURCE.json", "CC BY 4.0")])
    func shippedDataIsCredited(record: String, licence: String) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: root.appending(path: record).path))
        #expect(Credit.all.contains { $0.licence == licence })
    }

    @Test("a credit names the work once and links to its source and licence over https")
    func creditsAreComplete() {
        #expect(Set(Credit.all.map(\.id)).count == Credit.all.count)
        #expect(Credit.all.allSatisfy { !$0.name.isEmpty && $0.source.scheme == "https" && $0.licenceText.scheme == "https" })
    }
}
