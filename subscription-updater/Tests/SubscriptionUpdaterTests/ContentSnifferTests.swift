import Foundation
import Testing

@testable import SubscriptionUpdater

/// What a downloaded body is, from its type and its first lines.
struct ContentSnifferTests {
    private func data(_ s: String) -> Data { Data(s.utf8) }
    private func detect(_ s: String, _ type: String? = "text/plain") throws -> ContentFormat { try ContentSniffer.detect(data(s), contentType: type) }

    @Test("a body is a domain list, an .lsrules document, or refused")
    func contentSniffing() throws {
        #expect(try ContentSniffer.detect(Data("a.example.com\n".utf8), contentType: "text/plain; charset=utf-8") == .domainList)
        #expect(try ContentSniffer.detect(Data(" {\"rules\":[]}".utf8), contentType: "text/plain") == .lsrules)
        #expect(throws: (any Error).self) { try ContentSniffer.detect(Data("<html>".utf8), contentType: "text/plain") }
        #expect(throws: (any Error).self) { try ContentSniffer.detect(Data("a".utf8), contentType: "text/html") }
        #expect(throws: (any Error).self) { try ContentSniffer.detect(Data([0x61, 0, 0x62]), contentType: nil) }
        #expect(throws: (any Error).self) { try ContentSniffer.detect(Data(), contentType: nil) }
    }

    @Test("address lists are sniffed, and every list of names is a domain list")
    func sniffsAdblockAddressListAndKeepsOtherFormats() throws {
        #expect(try detect("[Adblock Plus 2.0]\n! x\n||a.example^\n") == .domainList)
        #expect(try detect("! only\n||a.example^\n||b.example^\nexample.org##.x\n") == .domainList)
        #expect(try detect("@@||a.example^\n||b.example^\n") == .domainList)
        #expect(try detect("# ips\n1.2.3.4\n10.0.0.0/8\n2001:db8::/32\n") == .addressList)
        #expect(try detect("1.2.3.4\n1.2.3.5\nfoo\n1.2.3.6\n1.2.3.7\n1.2.3.8\n") == .addressList, "one stray line in six stays an address list")
        #expect(try detect("ads.example.com\ntrack.example.net\n") == .domainList)
        #expect(try detect("0.0.0.0 ads.example.com\n127.0.0.1 t.example.net\n") == .domainList)
        #expect(try detect("! comment\nads.example.com\n") == .domainList)
        #expect(try detect("{\"name\": \"x\", \"denied-remote-addresses\": []}", "application/json") == .lsrules)
        #expect(try detect("1.2.3.4\nfoo\nbar\nbaz\n") == .domainList, "mostly not addresses")
        #expect(throws: (any Error).self) { try detect("<!DOCTYPE html><html>||a.example^") }
    }

    @Test("sniffing ignores a truncated last line")
    func sniffingIgnoresATruncatedLastLine() throws {
        var s = ""
        while s.utf8.count < 4090 { s += "1.2.3.4\n" }
        s += "999.9"  // cut inside the 4096-byte head
        let body = Data((s + String(repeating: "9", count: 100) + "\n").utf8)
        #expect(body.count > 4096)
        #expect(try ContentSniffer.detect(body, contentType: nil) == .addressList)
    }

    @Test("an address list is recognised behind a header of comments longer than the sniffed head")
    func addressListBehindALongCommentHeader() throws {
        let header = String(repeating: "# about this list and where it comes from\n", count: 200)
        let body = header + "1.2.3.4\n10.20.0.0/16\n2001:db8::1\n"
        #expect(header.utf8.count > 4096)
        #expect(try detect(body) == .addressList)
        #expect(try detect(header.replacingOccurrences(of: "\n", with: "\r\n") + "1.2.3.4\r\n") == .addressList)
        #expect(try detect(header + "ads.example.com\n") == .domainList)
    }
}
