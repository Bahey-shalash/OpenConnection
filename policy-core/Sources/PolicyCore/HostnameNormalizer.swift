import Foundation

/// Lowercase ACE (IDNA "A-label") hostnames. Parity spec rows 10, 11 and 24.
///
/// Original implementation of RFC 3492 Punycode plus a small IDNA-2003 style mapping step per label, written to
/// match the *shape* the spec recovered (ASCII input stays as is, other labels are mapped, then prefixed with
/// `xn--`): compatibility normalization (NFKC), lowercasing with the nameprep folds for sharp s and final sigma,
/// label separators U+3002/U+FF0E/U+FF61 read as ".", and the characters nameprep maps to nothing removed. The
/// vendor uses its own "loose nameprep"; its exact table is **unverified**, and no bidi or prohibited-character
/// tables are applied beyond rejecting anything that is not a letter, digit, hyphen or underscore after encoding.
public enum HostnameNormalizer {
    /// Spec rows 11 and 24 (High): the vendor keeps a trailing dot, so `example.com.` and `example.com` are different keys.
    /// `stripOne` is **this clone's own choice** for importers, where a user typing a root dot almost certainly means the plain name.
    public enum TrailingDot: Sendable { case significant, stripOne }

    /// Human-readable record of the mapping options in effect.
    public static let profile =
        "IDNA-2003 style: NFKC, lowercase with sharp-s and final-sigma folds, U+3002/U+FF0E/U+FF61 as '.', nameprep map-to-nothing characters "
        + "removed, no bidi checks; trailing dot significant unless stripOne is requested"
    public static let maximumNameBytes = 253
    public static let maximumLabelBytes = 63

    /// Returns the lowercase ACE form, or nil when the input cannot be a hostname.
    /// ASCII labels keep letters, digits, hyphen and underscore (vendor rules can hold underscores).
    public static func aceName(_ input: String, trailingDot: TrailingDot = .significant) -> String? {
        if isPlainName(input) { return input }
        var mapped = String.UnicodeScalarView()
        for scalar in input.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            switch scalar.value {
            case 0x3002, 0xFF61, 0xFF0E: mapped.append(".")
            case 0x00DF:
                mapped.append("s")
                mapped.append("s")
            case 0x03C2: mapped.append("\u{03C3}")
            case 0x00AD, 0x034F, 0x1806, 0x180B...0x180D, 0x200B...0x200D, 0x2060, 0xFE00...0xFE0F, 0xFEFF: continue
            default: mapped.append(scalar)
            }
        }
        var text = String(mapped)
        var rootDot = false
        if text.hasSuffix(".") {
            text.removeLast()
            rootDot = trailingDot == .significant
        }
        // The ACE form never has fewer bytes than the name has scalars (see `encodeLabel`), so a name this long is refused before any encoding.
        guard !text.isEmpty, text.unicodeScalars.count <= maximumNameBytes else { return nil }
        var labels: [String] = []
        for part in text.split(separator: ".", omittingEmptySubsequences: false) {
            guard let label = encodeLabel(String(part)) else { return nil }
            labels.append(label)
        }
        let joined = labels.joined(separator: ".") + (rootDot ? "." : "")
        return joined.utf8.count <= maximumNameBytes + (rootDot ? 1 : 0) ? joined : nil
    }

    /// Whether the input is a finished name already: what the mapping below would return unchanged. Nearly every name of a blocklist is one,
    /// and the mapping costs microseconds a name. False only means that the mapping has to decide.
    static func isPlainName(_ input: String) -> Bool { isPlainName(input.utf8) }
    static func isPlainName(_ input: some Sequence<UInt8>) -> Bool {
        var total = 0
        var label = 0
        var previous: UInt8 = 0
        for byte in input {
            total += 1
            switch byte {
            case UInt8(ascii: "."):
                guard label > 0, previous != UInt8(ascii: "-") else { return false }
                label = 0
            case UInt8(ascii: "-"):
                guard label > 0 else { return false }
                label += 1
            case 97...122, 48...57, UInt8(ascii: "_"): label += 1
            default: return false
            }
            guard label <= maximumLabelBytes else { return false }
            previous = byte
        }
        return label > 0 && previous != UInt8(ascii: "-") && total <= maximumNameBytes
    }

    /// The lowercase name of a hostname given only in ASCII (an international name must already be its punycode form), with spaces and tabs
    /// around it and one trailing dot dropped, or nil when it is not one: no IDNA mapping is applied, so a name with another character is
    /// refused instead of rewritten. For settings that take a name verbatim, such as the DNS proxy's domain exceptions (SRP-MDL-05).
    public static func asciiName(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard text.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        return aceName(text, trailingDot: .stripOne)
    }

    private static func encodeLabel(_ label: String) -> String? {
        let scalars = Array(label.unicodeScalars)
        // Punycode takes time in the square of the length, and a name in a downloaded file can be megabytes long. Every scalar takes at least
        // one byte of the encoded label (an ASCII one itself, any other at least one digit), so a longer label cannot become a valid one.
        guard !scalars.isEmpty, scalars.count <= maximumLabelBytes else { return nil }
        let encoded: String
        if scalars.allSatisfy({ $0.isASCII }) {
            encoded = label
        } else {
            guard let puny = Punycode.encode(scalars) else { return nil }
            encoded = "xn--" + puny
        }
        guard !encoded.isEmpty, encoded.utf8.count <= maximumLabelBytes, encoded.first != "-", encoded.last != "-",
            encoded.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
        else { return nil }
        return encoded
    }
}

/// RFC 3492 encoder (no decoder is needed: matching compares ACE strings).
enum Punycode {
    private static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

    static func encode(_ input: [Unicode.Scalar]) -> String? {
        var output: [UInt8] = input.filter { $0.isASCII }.map { UInt8($0.value) }
        let basicCount = output.count
        var handled = basicCount
        if basicCount > 0 { output.append(UInt8(ascii: "-")) }
        var n = initialN
        var delta = 0
        var bias = initialBias
        while handled < input.count {
            guard let next = input.map({ Int($0.value) }).filter({ $0 >= n }).min() else { return nil }
            let (product, overflow) = (next - n).multipliedReportingOverflow(by: handled + 1)
            guard !overflow else { return nil }
            delta += product
            n = next
            for scalar in input {
                let value = Int(scalar.value)
                if value < n { delta += 1 }
                if value == n {
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adapt(delta, handled + 1, handled == basicCount)
                    delta = 0
                    handled += 1
                }
            }
            delta += 1
            n += 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func digit(_ value: Int) -> UInt8 { UInt8(value < 26 ? 97 + value : 22 + value) }
    private static func adapt(_ delta: Int, _ points: Int, _ first: Bool) -> Int {
        var d = first ? delta / damp : delta / 2
        d += d / points
        var k = 0
        while d > ((base - tMin) * tMax) / 2 {
            d /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * d / (d + skew)
    }
}
