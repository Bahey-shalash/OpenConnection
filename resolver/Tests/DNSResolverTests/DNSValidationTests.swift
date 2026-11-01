import Foundation
import Testing

@testable import DNSResolver

struct DNSValidationTests {
    @Test("a query must be a single-question query, not a response")
    func queryMustBeASingleQuestionQuery() {
        #expect(throws: (any Error).self) { try DNSValidation.query(queryPacket(response: true)) }
        var multi = queryPacket()
        multi[5] = 2
        #expect(throws: (any Error).self) { try DNSValidation.query(multi) }
        #expect(throws: Never.self) { try DNSValidation.query(queryPacket()) }
    }

    @Test("a response is bound to its query by transaction, question and truncation")
    func responseIsBoundToItsQuery() throws {
        let query = queryPacket()
        #expect(throws: Never.self) { try DNSValidation.response(queryPacket(response: true), for: query) }
        #expect(throws: (any Error).self) { try DNSValidation.response(queryPacket(id: 9, response: true), for: query) }
        var wrongQuestion = queryPacket(response: true)
        wrongQuestion[13] = 120
        #expect(throws: (any Error).self) { try DNSValidation.response(wrongQuestion, for: query) }
        #expect(throws: (any Error).self) { try DNSValidation.response(queryPacket(response: true, truncated: true), for: query) }
        #expect(try DNSValidation.response(queryPacket(response: true, truncated: true), for: query, permitTruncated: true).isTruncated)
    }
}
