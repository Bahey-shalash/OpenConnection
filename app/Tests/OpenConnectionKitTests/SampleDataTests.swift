import Foundation
import Testing

@testable import OpenConnectionKit

/// The sample rules of the demonstration, which only a development build has.
@MainActor struct SampleDataTests {
    @Test("the sample data loads a valid configuration")
    func sampleDataLoadsAValidConfiguration() throws {
        let store = makeStore()
        try SampleData.load(into: store.repository)
        #expect(throws: Never.self) { try store.configuration.validate() }
        #expect(!store.blocklists.isEmpty)
        #expect(!RuleQuery.rules(in: store.repository, item: .unapproved).isEmpty)
        #expect(!RuleQuery.rules(in: store.repository, item: .temporary).isEmpty)
    }
}
