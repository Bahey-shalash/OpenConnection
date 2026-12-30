import Foundation
import Testing
@testable import PolicyCore

/// `HostnameNormalizer`: the ACE form of a name (spec row 10) and the plain ASCII name a setting takes verbatim (SRP-CFG-06).
struct HostnameNormalizerTests {
    @Test(
        "a name is written in ACE form as the recovered vectors say",
        arguments: [
            ("bücher.example", "xn--bcher-kva.example"),
            // Row 24: the trailing dot is kept.
            ("MÜNCHEN.de.", "xn--mnchen-3ya.de."),
            // IDNA-2003 folds the sharp s.
            ("Straße.example", "strasse.example"),
            // Nameprep maps joiners to nothing.
            ("a\u{200D}b.example", "ab.example"), ("Example.COM", "example.com"), ("xn--bcher-kva.example", "xn--bcher-kva.example"),
            ("例え.テスト", "xn--r8jz45g.xn--zckzah"),
            // Fullwidth letters and the ideographic full stop map.
            ("ＥＸＡＭＰＬＥ。ｃｏｍ", "example.com"), ("a_b.example", "a_b.example"), ("ex\u{00AD}ample.com", "example.com")
        ])
    func nameIsWrittenInACEFormAsThePrecedenceVectorsSay(name: String, expected: String) {
        #expect(HostnameNormalizer.aceName(name) == expected)
    }

    @Test("a trailing dot can be stripped on request")
    func trailingDotCanBeStrippedOnRequest() {
        #expect(HostnameNormalizer.aceName("MÜNCHEN.de.", trailingDot: .stripOne) == "xn--mnchen-3ya.de")
    }

    @Test(
        "a malformed name has no ACE form",
        arguments: [
            "", ".", "a..b", ".a", "-a.example", "a-.example", "a b.example", "a/b", "a..", "example.com..",
            String(repeating: "a", count: 64) + ".example", String(repeating: "ü", count: 60) + ".example",
            Array(repeating: String(repeating: "a", count: 50), count: 6).joined(separator: ".")
        ])
    func malformedNameHasNoACEForm(name: String) {
        #expect(HostnameNormalizer.aceName(name) == nil)
    }

    /// Punycode takes time in the square of a label's length: without the limit on scalars each of these names takes over a minute.
    @Test("a name far over the limits is refused before it is encoded", arguments: [1, 300])
    func nameFarOverTheLimitsIsRefusedBeforeItIsEncoded(labels: Int) {
        let distinct = String(String.UnicodeScalarView((0x4E00..<0x4E00 + 20_000).compactMap(Unicode.Scalar.init)))
        let name = Array(repeating: distinct, count: labels).joined(separator: ".")
        let start = ContinuousClock.now
        #expect(HostnameNormalizer.aceName(name) == nil)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    /// The length is judged after the mapping: the characters it removes do not count.
    @Test("ignored characters do not count towards the limits of a name")
    func ignoredCharactersDoNotCountTowardsTheLimits() {
        let label = String(repeating: "a", count: 63)
        #expect(HostnameNormalizer.aceName(label + String(repeating: "\u{00AD}", count: 300) + ".example") == label + ".example")
    }

    @Test(
        "an ASCII name is kept in its canonical form",
        arguments: [
            ("Corp.Example.com.", "corp.example.com"),
            // A single label is a name.
            ("  lan\t", "lan"), ("_srv.local", "_srv.local"), ("xn--bcher-kva.de", "xn--bcher-kva.de"),
            (String(repeating: "a", count: 63) + ".com", String(repeating: "a", count: 63) + ".com")
        ])
    func asciiNameIsKeptInItsCanonicalForm(name: String, expected: String) {
        #expect(HostnameNormalizer.asciiName(name) == expected)
    }

    @Test(
        "a name that is not plain ASCII is refused",
        arguments: [
            "", ".", "bad domain!", "-x.com", "x-.com", "a..b", "a.b..", String(repeating: "a", count: 64) + ".com", "bücher.de", "bücher.de.",
            "ｅxample.com", "example\u{3002}com", "a b.com", "x@y.com",
            // 255 bytes
            Array(repeating: String(repeating: "a", count: 63), count: 4).joined(separator: ".")
        ])
    func nameThatIsNotPlainASCIIIsRefused(text: String) {
        #expect(HostnameNormalizer.asciiName(text) == nil)
    }

    /// `aceName` returns a plain name unchanged without mapping it, so the shortcut may only accept what the mapping would return as it is.
    @Test("the shortcut for plain names accepts exactly what the mapping leaves unchanged")
    func theShortcutAcceptsExactlyWhatTheMappingLeavesUnchanged() {
        let long = String(repeating: "a", count: 63)
        let accepted = [
            "example.com", "a", "a_b.c-d.e9", "xn--bcher-kva.example", long + ".com",
            [long, long, long, String(repeating: "b", count: 61)].joined(separator: ".")
        ]
        let left = [
            "", ".", "a.", ".a", "a..b", "-a.com", "a-.com", "a.com-", "Example.com", "b\u{FC}cher.example", "a b", "a/b", long + "a.com",
            [long, long, long, String(repeating: "b", count: 62)].joined(separator: ".")
        ]
        for name in accepted {
            #expect(HostnameNormalizer.isPlainName(name), "\(name)")
            // The capital letter sends the same name through the mapping.
            #expect(HostnameNormalizer.aceName(name.prefix(1).uppercased() + name.dropFirst()) == name)
        }
        for name in left { #expect(!HostnameNormalizer.isPlainName(name), "\(name)") }
        #expect(HostnameNormalizer.aceName("a-.com") == nil && HostnameNormalizer.aceName(".a") == nil && HostnameNormalizer.aceName("a.") == "a.")
    }
}
