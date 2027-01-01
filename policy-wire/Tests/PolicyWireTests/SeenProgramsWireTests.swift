import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

/// The messages of the call that tells the app how programs were recognised.
struct SeenProgramsWireTests {
    private let topic = "SeenProgramsWire"

    @Test("the request and the reply have goldens")
    func theRequestAndTheReplyHaveGoldens() throws {
        let revision = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        try GoldenFile.expectCodable(
            SeenProgramsReply(
                revision: revision,
                programs: [
                    SeenProgram(
                        identity: ProcessIdentity(
                            path: "/Applications/App.app/Contents/MacOS/App", codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456",
                            signatureTrusted: true), varies: true), SeenProgram(identity: ProcessIdentity(path: "/opt/tool"))
                ]), topic, "SeenProgramsReply.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
        let query = try WireCoding.decoder.decode(SeenProgramsQuery.self, from: Data("{}".utf8))
        #expect(query.known == nil)
        #expect(AgentOperation.seenPrograms.authority == OperationAuthority(.boundConnection, origin: .access(.readHistory)))
    }

    @Test("only a trusted signature with a team and an identifier is a developer's")
    func whatIsADevelopers() {
        func has(_ code: String?, _ team: String?, _ trusted: Bool?) -> Bool {
            SeenProgram(identity: ProcessIdentity(path: "/a", codeIdentifier: code, teamIdentifier: team, signatureTrusted: trusted)).hasDeveloper
        }
        #expect(has("com.example.app", "TEAM123456", true))
        #expect(!has("com.example.app", "TEAM123456", nil) && !has("com.example.app", "TEAM123456", false))
        #expect(!has("com.example.app", nil, true) && !has(nil, "TEAM123456", true))
    }
}
