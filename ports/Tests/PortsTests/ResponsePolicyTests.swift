import HTTPTransport
import Testing

struct ResponsePolicyTests {
    private typealias Outcome = Result<ResponsePolicy.Verdict, ResponsePolicy.Rejection>

    private static let statuses: [(status: Int, conditional: Bool, expected: Outcome)] = [
        (200, false, .success(.content)),
        (200, true, .success(.content)),
        (304, true, .success(.notModified)),
        (304, false, .failure(.unexpectedNotModified)),
        (204, false, .failure(.status(204))),
        (301, false, .failure(.status(301))),
        (404, true, .failure(.status(404))),
        (500, false, .failure(.status(500)))
    ]

    @Test("a status is accepted as content, as not modified for a conditional request, or refused", arguments: statuses)
    private func statusIsJudged(status: Int, conditional: Bool, expected: Outcome) {
        let actual = Result { () throws(ResponsePolicy.Rejection) in
            try ResponsePolicy().evaluate(status: status, headers: [:], conditional: conditional)
        }
        #expect(actual == expected)
    }

    private static let contentTypes: [(header: String?, expected: Outcome)] = [
        ("text/plain", .success(.content)),
        ("Text/Plain; charset=utf-8", .success(.content)),
        ("application/json", .success(.content)),
        ("text/html", .failure(.contentType("text/html"))),
        (nil, .failure(.contentType(nil))),
        ("", .failure(.contentType(nil)))
    ]

    @Test("a content type is accepted when it is in the set, ignoring case and parameters", arguments: contentTypes)
    private func contentTypeIsJudged(header: String?, expected: Outcome) {
        let policy = ResponsePolicy(contentTypes: ["text/plain", "application/json"])
        let headers = header.map { ["Content-Type": $0] } ?? [:]
        let actual = Result { () throws(ResponsePolicy.Rejection) in try policy.evaluate(status: 200, headers: headers, conditional: false) }
        #expect(actual == expected)
    }

    @Test("any content type is accepted when no set is given")
    func anyContentTypeWithoutASet() throws {
        #expect(try ResponsePolicy().evaluate(status: 200, headers: [:], conditional: false) == .content)
    }
}
