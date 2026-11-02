import Foundation
import Testing

@testable import DNSResolver

/// The response head rules (RFC 9113 section 8.3) that `HTTP2ResponseHead` applies to a decoded header block.
struct HTTP2ResponseHeadTests {
    @Test("a final head carries the status, the first content type and the length")
    func finalHeadCarriesTheStatusTheFirstContentTypeAndTheLength() throws {
        let head = try HTTP2ResponseHead([
            header(":status", "200"), header("content-type", "application/dns-message"), header("content-type", "text/plain"),
            header("content-length", "33"), header("content-length", "33")
        ])
        #expect(head.status == 200)
        #expect(head.contentType == "application/dns-message")
        #expect(head.contentLength == 33)
        #expect(!head.isInformational)
        #expect(try HTTP2ResponseHead([header(":status", "103")]).isInformational)
    }

    @Test(
        "each broken rule fails the stream with its own text",
        arguments: [
            ("a pseudo-header after a regular field", [header("x", "y"), header(":status", "200")], malformedPseudo),
            ("two statuses", [header(":status", "200"), header(":status", "200")], malformedPseudo),
            ("a request pseudo-header in a response", [header(":path", "/")], malformedPseudo),
            ("a status that is not three digits", [header(":status", "20")], malformedPseudo),
            ("a status that is not a number", [header(":status", "abc")], malformedPseudo),
            ("no status", [header("x", "y")], ResolverError.transport("HTTP/2 response without :status")),
            ("a negative length", [header(":status", "200"), header("content-length", "-1")], badLength),
            ("a length that is not a number", [header(":status", "200"), header("content-length", "x")], badLength),
            ("two different lengths", [header(":status", "200"), header("content-length", "1"), header("content-length", "2")], badLength)
        ])
    func brokenRuleFailsTheStreamWithItsOwnText(label: String, headers: [HPACKHeader], expected: ResolverError) {
        #expect(throws: expected, "\(label)") { try HTTP2ResponseHead(headers) }
    }
}

private func header(_ name: String, _ value: String) -> HPACKHeader { HPACKHeader(name: name, value: value) }
private let malformedPseudo = ResolverError.transport("HTTP/2 malformed pseudo-header")
private let badLength = ResolverError.transport("HTTP/2 malformed content-length")
