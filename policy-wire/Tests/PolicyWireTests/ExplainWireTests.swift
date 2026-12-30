import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

/// The explanation's messages: their goldens, the defaults of a request and what the authorization table says about the call.
struct ExplainWireTests {
    private let topic = "ExplainWire"

    @Test("the request and the reply have goldens")
    func theRequestAndTheReplyHaveGoldens() throws {
        let process = ProcessIdentity(path: "/Applications/Example.app/Contents/MacOS/Example", codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456")
        let request = ExplainRequest(host: "ads.example.com", address: "192.0.2.5", port: 8443, transport: .udp, process: process)
        try GoldenFile.expectCodable(request, topic, "ExplainRequest.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
        let entry = ExplainedRule(ruleID: "e1", action: .deny, groupID: "ads", groupName: "Ads", isBlocklist: true, destination: "example.com")
        let reply = ExplainReply(
            revision: 7, activeProfileID: "home", mode: .interactive, lookup: ExplainedLookup(blockingEnabled: true, blockedBy: entry),
            connection: ExplainedVerdict(action: .deny, rule: entry, reason: "Matched e1"), connectionOtherwise: ExplainedVerdict(action: .ask, reason: "Mode"),
            matching: [entry],
            exceptions: [
                ExplainedException(
                    groupID: "more", groupName: "More",
                    exception: ListException(id: "x", name: "ads.example.com", expiresAt: Date(timeIntervalSince1970: 1_800_000_000)))
            ], addressRulesChecked: true)
        try GoldenFile.expectCodable(reply, topic, "ExplainReply.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
    }

    @Test("the names behind a name are optional, so an older service's lookup still reads")
    func theNamesBehindANameAreOptional() throws {
        let entry = ExplainedRule(ruleID: "e1", action: .deny, destination: "cdn.example")
        let lookup = ExplainedLookup(blockingEnabled: true, blockedBy: entry, aliases: ["edge.cdn.example"], blockedAlias: "edge.cdn.example")
        try GoldenFile.expectCodable(lookup, topic, "ExplainedLookupAliases.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
        #expect(try WireCoding.decoder.decode(ExplainedLookup.self, from: Data(#"{"blockingEnabled":true}"#.utf8)) == ExplainedLookup(blockingEnabled: true))
    }

    @Test("what decided without a rule is optional, so an older service's verdict still reads")
    func theCauseIsOptional() throws {
        let verdict = ExplainedVerdict(action: .allow, reason: "Apple program allowed by setting", cause: .appleProgram)
        try GoldenFile.expectCodable(verdict, topic, "ExplainedVerdictCause.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
        let older = try WireCoding.decoder.decode(ExplainedVerdict.self, from: Data(#"{"action":"ask","reason":"Mode"}"#.utf8))
        #expect(older == ExplainedVerdict(action: .ask, reason: "Mode"))
    }

    @Test("a request can name the helper that opens the connection")
    func aRequestCanNameTheHelper() throws {
        let request = ExplainRequest(
            host: "a.example", process: ProcessIdentity(path: "/bin/app"), isAppleProgram: false, helper: ProcessIdentity(path: "/usr/bin/ssh"),
            isAppleHelper: true)
        try GoldenFile.expectCodable(request, topic, "ExplainRequestHelper.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
    }

    @Test("a request asks about TCP port 443 of the caller's own connections")
    func theDefaultsAndTheAuthority() throws {
        let request = ExplainRequest(host: "a.example")
        #expect(request.port == 443)
        #expect(request.transport == .tcp)
        #expect(request.version == WireVersion.agent)
        #expect(try WireCoding.decoder.decode(ExplainRequest.self, from: Data(#"{"transport":"tcp"}"#.utf8)).version == WireVersion.initial)
        #expect(AgentOperation.explain.authority == OperationAuthority(.boundConnection))
    }
}
