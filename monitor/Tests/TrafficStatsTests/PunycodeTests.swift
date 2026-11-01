import Testing

@testable import TrafficStats

/// `Punycode`: the encoder, against known vectors of RFC 3492 and of the public suffix list.
struct PunycodeTests {
    @Test(
        "a label is encoded to its known punycode form",
        arguments: [
            ("bücher", "bcher-kva"), ("münchen", "mnchen-3ya"), ("公司", "55qx5d"), ("中国", "fiqs8s"), ("ドメイン名例", "eckwd4c7cu47r2wf"), ("☃", "n3h")
        ])
    func labelIsEncodedToItsKnownPunycodeForm(label: String, encoded: String) {
        #expect(Punycode.encode(Array(label.unicodeScalars)) == encoded)
    }
}
