import Foundation
import PolicyCore
import PolicyWire
import Testing

/// The closed vocabularies that used to be bare strings (CC-SVC-07): each keeps its text and survives a value from a newer peer.
struct WireVocabularyTests {
    /// One vocabulary type with the wire text of every value it knows.
    struct Vocabulary: Sendable, CustomTestStringConvertible {
        let name: String
        let check: @Sendable (SourceLocation) throws -> Void
        var testDescription: String { name }

        init<V: WireVocabulary>(_ type: V.Type, _ texts: [String]) {
            name = "\(V.self)"
            check = { location in try WireVocabularyTests.verify(V.self, texts, sourceLocation: location) }
        }
    }

    /// Expects the wire text of every known value, and that a text this build does not know survives a round trip as `unknown`.
    private static func verify<V: WireVocabulary>(_ type: V.Type, _ texts: [String], sourceLocation: SourceLocation) throws {
        #expect(V.known.map(\.rawValue) == texts, "\(V.self)", sourceLocation: sourceLocation)
        for value in V.known {
            #expect(try WireCoding.decoder.decode(V.self, from: WireCoding.encoder.encode(value)) == value, sourceLocation: sourceLocation)
        }
        let future = try WireCoding.decoder.decode([V].self, from: Data(#"["from-a-newer-peer"]"#.utf8))
        #expect(future == [V.unknown("from-a-newer-peer")], sourceLocation: sourceLocation)
        #expect(String(decoding: try WireCoding.encoder.encode(future), as: UTF8.self) == #"["from-a-newer-peer"]"#, sourceLocation: sourceLocation)
    }

    static let vocabularies: [Vocabulary] = [
        Vocabulary(TrafficOutcome.self, ["allowed", "denied", "unknown"]),
        Vocabulary(TrafficStoreState.self, ["ok", "rollback-detected", "unavailable"]),
        Vocabulary(SubscriptionUpdateOutcome.self, ["updated", "notModified", "failed", "skipped"]),
        Vocabulary(NetworkInterfaceKind.self, ["wifi", "wired", "cellular", "loopback", "other"]),
        Vocabulary(UnknownNetworkSetting.self, ["ask", "deactivate", "nothing", "activate"]),
        Vocabulary(DNSResolverTransport.self, ["udp", "tcp", "tls", "https", "quic"]),
        Vocabulary(DNSQueryChannel.self, ["udp", "tcp"]),
        Vocabulary(DNSQueryRoute.self, ["exception", "profile", "base"]),
        Vocabulary(FilterFailMode.self, ["allow", "denyOnOverload", "denyAll"])
    ]

    /// Pins CC-SVC-07: the vocabularies that used to be bare strings keep exactly the text they had.
    @Test("a vocabulary keeps the text of its values and accepts an unknown value", arguments: vocabularies)
    func vocabularyKeepsItsTextAndAcceptsUnknownValues(vocabulary: Vocabulary) throws {
        try vocabulary.check(#_sourceLocation)
    }

    @Test("a statistics row without a recorded verdict says unknown, which is a known value")
    func unrecordedOutcomeIsAKnownValue() {
        #expect(TrafficOutcome(rawValue: "unknown") == .unrecorded)
    }

    @Test("the unknown-network setting is read from the settings JSON, and defaults to ask")
    func unknownNetworkSettingIsReadFromTheSettings() {
        #expect(ServiceSettings(json: Data(#"{"settings":{"profiles":{"unknownNetwork":"activate"}}}"#.utf8)).unknownNetwork == .activate)
        #expect(ServiceSettings(json: Data("{}".utf8)).unknownNetwork == .ask)
    }

    /// Owner decision 1: an absent key, a value of another type and the app's own value.
    @Test("the fail mode is read from the settings JSON: absent and mistyped values mean allow, an unknown text is kept")
    func failModeIsReadFromTheSettings() {
        #expect(ServiceSettings(json: Data("{}".utf8)).filterFailMode == .allow)
        #expect(ServiceSettings(json: Data(#"{"settings":{"general":{"filterFailMode":true}}}"#.utf8)).filterFailMode == .allow)
        #expect(ServiceSettings(json: Data(#"{"settings":{"general":{"filterFailMode":"denyAll"}}}"#.utf8)).filterFailMode == .denyAll)
        #expect(ServiceSettings(json: Data(#"{"settings":{"general":{"filterFailMode":"later"}}}"#.utf8)).filterFailMode == .unknown("later"))
    }
}
