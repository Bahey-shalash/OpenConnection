import Foundation
import Testing
@testable import PolicyCore

struct BlocklistParserTests {
    @Test("a domain list and a hosts list parse strictly into sorted names with the rejected line numbers")
    func domainListAndAHostsListParseStrictlyIntoSortedNamesWithTheRejectedLineNumbers() throws {
        let result = try BlocklistParser.parse(
            Data(
                """
                # comment
                EXAMPLE.com.
                0.0.0.0 tracker.example ads.example # hosts
                127.0.0.1 localhost
                example.com
                https://malicious.example
                *.wildcard.example
                good.example bad..example
                ::1 ipv6.example
                """.utf8))
        #expect(result.domains == ["ads.example", "example.com", "ipv6.example", "tracker.example", "wildcard.example"])
        #expect(result.rejectedLineNumbers == [6, 8])
        let rules = BlocklistParser.rules(from: result, groupID: "privacy")
        #expect(rules.count == 5)
        #expect(rules.first?.id == BlocklistParser.rules(from: result, groupID: "privacy").first?.id)
        #expect(rules.first?.id != BlocklistParser.rules(from: result, groupID: "other").first?.id)
        #expect(throws: (any Error).self) { try BlocklistParser.parse(Data([0xff])) }
    }

    /// Hosts files open with the machine's own names, `local` among them, which used to block every `.local` device on the network.
    @Test("a name without a dot is not blocked: a hosts file's own names are skipped, one on a line of its own is rejected")
    func aNameWithoutADotIsNotBlocked() throws {
        let hosts = "127.0.0.1 localhost\n127.0.0.1 local\n::1 ip6-localhost ip6-loopback\n0.0.0.0 ads.example\ncom\nlocalhost\n"
        let result = try BlocklistParser.parse(Data(hosts.utf8))
        #expect(result.domains == ["ads.example"])
        #expect(result.rejectedLineNumbers == [5])
    }

    @Test("a wildcard line means its name, and one bad name on a hosts-file line does not take the others with it")
    func wildcardLinesAndPartlyBadHostsLines() throws {
        let list = "*.ads.example\n*.com\n*.*.example\n0.0.0.0 good.example bad_name.example\n0.0.0.0 0.0.0.0\n"
        let result = try BlocklistParser.parse(Data(list.utf8))
        #expect(result.domains == ["ads.example", "good.example"])
        #expect(result.rejectedLineNumbers == [2, 3, 4, 5])
    }

    @Test("a subscription URL must be https")
    func subscriptionURLMustBeHTTPS() throws {
        #expect(try BlocklistParser.validateSubscriptionURL("https://example.com/list.txt").scheme == "https")
    }

    @Test(
        "a subscription URL with another scheme, credentials, no host or a fragment is refused",
        arguments: [
            "http://example.com/list", "https://user:password@example.com/list", "file:///etc/hosts", "https:///", "https://example.com/list#fragment"
        ])
    func subscriptionURLWithAnotherSchemeCredentialsNoHostOrAFragmentIsRefused(value: String) {
        #expect(throws: (any Error).self) { try BlocklistParser.validateSubscriptionURL(value) }
    }

    /// Pins invariants.md M18: `!` lines are skipped; IP addresses, names with an underscore, lines over 4,096 bytes and malformed
    /// lines are rejected by line number; trailing dots go and IDN names become ACE; more than 16 MiB is refused.
    @Test("skipped, rejected and normalised lines are told apart and a list over 16 MiB is refused")
    func skippedRejectedAndNormalisedLinesAreToldApartAndAListOver16MiBIsRefused() throws {
        let long = String(repeating: "a", count: 4_090) + ".example"
        let text = ["! adblock header", "192.0.2.1", "0.0.0.0 192.0.2.2", "my_host.example", long, "B\u{FC}cher.Example.", "ok.example", "ok.example"]
        let result = try BlocklistParser.parse(Data(text.joined(separator: "\n").utf8))
        #expect(result.domains == ["ok.example", "xn--bcher-kva.example"])
        #expect(result.rejectedLineNumbers == [2, 3, 4, 5])
        #expect(throws: (any Error).self) { try BlocklistParser.parse(Data(repeating: UInt8(ascii: "a"), count: 16 * 1024 * 1024 + 1)) }
    }

    /// BUG-SUB-02: CRLF and CR lists number their lines like LF lists.
    @Test("rejected line numbers are the same for LF, CRLF and CR", arguments: ["\n", "\r\n", "\r"])
    func rejectedLineNumbersAreTheSameForLFCRLFAndCR(separator: String) throws {
        let lines = ["ok.example", "bad_name.example", "also.example", "bad_two.example"]
        let result = try BlocklistParser.parse(Data(lines.joined(separator: separator).utf8))
        #expect(result.rejectedLineNumbers == [2, 4])
        #expect(result.domains == ["also.example", "ok.example"])
    }

    @Test("lines are split on LF, CRLF and CR alike")
    func linesAreSplitOnLFCRLFAndCRAlike() {
        #expect(BlocklistParser.splitLines("a\r\nb\r\n\r\nc") == ["a", "b", "", "c"])
        #expect(BlocklistParser.splitLines("a\n\rb") == ["a", "", "b"])
    }
}
