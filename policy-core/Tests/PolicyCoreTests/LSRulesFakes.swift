import Foundation
import Testing
@testable import PolicyCore

/// Shared helpers for the `.lsrules` suites: the committed sources directory, import helpers and a flow builder.
enum LSRulesFixture {
    static let sourcesDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("InteroperabilitySources")

    static func options(_ group: String = "g", unknown: LSRulesImportOptions.UnknownKeys = .reject, blocklist: Bool = false, failOnLoss: Bool = false)
        -> LSRulesImportOptions
    {
        LSRulesImportOptions(groupID: group, unknownKeys: unknown, asBlocklistGroup: blocklist, failOnLoss: failOnLoss)
    }
    static func importText(_ text: String, _ options: LSRulesImportOptions = options()) throws -> LSRulesImportResult {
        try LSRulesImporter.import(Data(text.utf8), options: options)
    }
    /// One rule wrapped in a minimal valid file.
    static func file(rule body: String) -> String { #"{"name": "t", "rules": [{\#(body)}]}"# }
    static func importRule(_ body: String) throws -> Rule {
        let result = try importText(file(rule: body))
        #expect(result.rules.count == 1)
        return result.rules[0]
    }
    static func issues(_ text: String, _ options: LSRulesImportOptions = options()) -> [LSRulesIssue] {
        do {
            _ = try importText(text, options)
            return []
        } catch let LSRulesError.invalid(issues) { return issues } catch { return [LSRulesIssue(path: "", message: "\(error)")] }
    }
    static func canonical<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
    }
    static func flow(
        _ address: String = "203.0.113.5", port: UInt16? = 443, names: [String]? = nil, transport: Transport = .tcp, direction: Direction = .outgoing,
        process: ProcessIdentity = ProcessIdentity(path: "/Applications/Test.app/Contents/MacOS/Test"), protocolNumber: UInt32? = nil
    ) -> Flow {
        var flow = Flow(
            id: UUID().uuidString, process: process, userID: 501, direction: direction, transport: transport, remoteAddress: address, remotePort: port,
            verifiedHostnames: names, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.protocolNumber = protocolNumber
        return flow
    }
    /// One rule of every documented kind and key, and the short form lists: the fixed point of the round trip.
    static let everything = """
        {
          "name": "Everything", "description": "One of every documented key.",
          "rules": [
            {"process": "/Applications/Safari.app/Contents/MacOS/Safari", "via": "/sbin/ping", "remote-hosts": ["B.example", "a.example."], \
        "direction": "outgoing", "action": "allow", "priority": "high", "ports": "443, 80, 20-30", "protocol": "tcp", "notes": "first"},
            {"process": "identifier.MLZF7K7B5R/at.obdev.littlesnitch", "remote-domains": "obdev.at", "action": "allow", "disabled": true},
            {"process": "any", "remote-addresses": "10.0.0.0/8, 192.168.0.1-192.168.0.9, 2001:db8::/32", "action": "deny", "direction": "incoming", \
        "protocol": "gre"},
            {"process": "any", "remote": "local-net", "action": "allow"},
            {"process": "any", "remote": "multicast"},
            {"process": "any", "remote": "broadcast", "action": "deny", "ports": "67-68", "protocol": "udp"},
            {"process": "any", "via": "identifier.APPLE/com.apple.curl", "remote": "bonjour", "action": "allow", "direction": "outgoing"},
            {"process": "any", "remote": "any", "action": "deny", "notes": "%REMOTE% stays literal here"},
            {"process": "any", "remote-domains": "ads.example", "action": "deny"},
            {"process": "any", "remote-addresses": "203.0.113.77", "action": "deny", "ports": "any", "protocol": "icmp"}
          ],
          "denied-remote-domains": ["tracker.example", "Metrics.Example."],
          "denied-remote-hosts": ["telemetry.vendor.example"],
          "denied-remote-addresses": ["198.51.100.0/24", "2001:db8:1::5"],
          "denied-remote-notes": "Blocked by Everything: %REMOTE%"
        }
        """
    static func htmlExamples() throws -> [String] {
        let html = try String(contentsOf: sourcesDirectory.appendingPathComponent("lsrules7.html"), encoding: .utf8)
        var examples: [String] = []
        var rest = html[...]
        while let start = rest.range(of: "<pre><code class=\"language-json\">"),
            let end = rest.range(of: "</code></pre>", range: start.upperBound..<rest.endIndex)
        {
            examples.append(
                String(rest[start.upperBound..<end.lowerBound]).replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">"))
            rest = rest[end.upperBound...]
        }
        return examples
    }
}
