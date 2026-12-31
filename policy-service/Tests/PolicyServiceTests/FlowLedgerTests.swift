import Foundation
import PolicyCore
import Testing

@testable import PolicyService

/// The comparisons of flows are held against what they replaced, the flow's encoding with sorted keys: whatever that accepted as the same
/// is accepted, and whatever it told apart still is.
struct FlowLedgerTests {
    private typealias Change = (inout Flow) -> Void

    private static func encoding(_ admitted: Flow) throws -> Data {
        var flow = admitted
        if flow.remotePort == 53 { flow.assertedHostname = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(flow)
    }
    /// What a question was made of before, apart from the evidence.
    private static func asked(_ admitted: Flow, anyRun: Bool) throws -> Data {
        var flow = admitted
        if anyRun {
            flow.process.instanceID = nil
            flow.helper?.instanceID = nil
        }
        flow.id = ""
        flow.timestamp = Date(timeIntervalSince1970: 0)
        if flow.direction == .incoming { flow.remotePort = nil } else { flow.localPort = nil }
        if flow.connectName != nil || flow.verifiedHostnames?.isEmpty == false { flow.remoteAddress = "" }
        if flow.remotePort == 443, flow.transport == .udp { flow.transport = .tcp }
        if let name = flow.assertedHostname.flatMap({ HostnameNormalizer.aceName($0, trailingDot: .stripOne) }),
            flow.verifiedHostnames?.contains(name) == true
        {
            flow.assertedHostname = nil
        }
        flow.suspectedHostnames = nil
        return try encoding(flow)
    }

    // Every text has an accented letter, so that another spelling of it is a change to try.
    private static func identity(_ name: String) -> ProcessIdentity {
        var identity = ProcessIdentity(
            path: "/Apps/Caf\u{e9} \(name)", codeIdentifier: "com.caf\u{e9}.\(name)", teamIdentifier: "T\u{e9}AM", signatureTrusted: true,
            instanceID: "instance-\u{e9}-\(name)")
        identity.combinedIdentifier = "combined-\u{e9}"
        identity.appGroup = .macOS
        identity.storedRequirement = .satisfied
        return identity
    }
    private static var full: Flow {
        var flow = Flow(
            id: "flow-\u{e9}", process: identity("app"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1-\u{e9}",
            remotePort: 443, verifiedHostnames: ["caf\u{e9}.example", "b.example"], profileID: "work-\u{e9}",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000.123_456_7))
        flow.helper = identity("helper")
        flow.assertedHostname = "other-\u{e9}.example"
        flow.suspectedHostnames = ["s\u{e9}.example"]
        flow.isLocalNetwork = false
        flow.loginSessionID = "session-\u{e9}"
        flow.bootID = "boot-\u{e9}"
        flow.localPort = 50_000
        flow.protocolNumber = 6
        flow.connectName = "connect-\u{e9}.example"
        return flow
    }
    private static var bare: Flow {
        Flow(
            id: "bare", process: ProcessIdentity(path: "/bin/bare"), userID: 0, direction: .outgoing, transport: .udp, remoteAddress: "192.0.2.2",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
    }
    /// A full flow and a bare one, to a DNS server, coming in, over QUIC, and with a reported name that is verified.
    private static var bases: [Flow] {
        var lookup = full
        lookup.remotePort = 53
        var incoming = full
        incoming.direction = .incoming
        incoming.connectName = nil
        incoming.verifiedHostnames = nil
        var quic = full
        quic.transport = .udp
        quic.connectName = nil
        quic.verifiedHostnames = []
        var confirmed = full
        confirmed.assertedHostname = "b.example"
        return [full, bare, lookup, incoming, quic, confirmed]
    }

    private static func respelled(_ text: String) -> String { text.decomposedStringWithCanonicalMapping }
    private static func changes(of text: WritableKeyPath<ProcessIdentity, String?>) -> [(inout ProcessIdentity) -> Void] {
        [{ $0[keyPath: text] = "changed" }, { $0[keyPath: text] = nil }, { $0[keyPath: text] = "" }, { $0[keyPath: text] = $0[keyPath: text].map(respelled) }]
    }
    private static var identityChanges: [String: [(inout ProcessIdentity) -> Void]] {
        [
            "path": [{ $0.path = "changed" }, { $0.path = respelled($0.path) }], "codeIdentifier": changes(of: \.codeIdentifier),
            "teamIdentifier": changes(of: \.teamIdentifier), "instanceID": changes(of: \.instanceID),
            "combinedIdentifier": changes(of: \.combinedIdentifier), "signatureTrusted": [{ $0.signatureTrusted = false }, { $0.signatureTrusted = nil }],
            "appGroup": [{ $0.appGroup = .simulator }, { $0.appGroup = nil }],
            "storedRequirement": [{ $0.storedRequirement = .unsatisfied }, { $0.storedRequirement = nil }]
        ]
    }
    private static func changes(of text: WritableKeyPath<Flow, String?>) -> [Change] {
        [{ $0[keyPath: text] = "changed" }, { $0[keyPath: text] = nil }, { $0[keyPath: text] = "" }, { $0[keyPath: text] = $0[keyPath: text].map(respelled) }]
    }
    private static func changes(of names: WritableKeyPath<Flow, [String]?>) -> [Change] {
        [
            { $0[keyPath: names] = ["changed"] }, { $0[keyPath: names] = nil }, { $0[keyPath: names] = [] },
            { $0[keyPath: names] = $0[keyPath: names]?.map(respelled) }, { $0[keyPath: names] = $0[keyPath: names]?.reversed() },
            { $0[keyPath: names] = ($0[keyPath: names] ?? []) + ["more.example"] }
        ]
    }
    private static func later(by seconds: TimeInterval) -> Change { { $0.timestamp = $0.timestamp.addingTimeInterval(seconds) } }
    /// Ways to change each field of `Flow`, under the field's name.
    private static var changes: [String: [Change]] {
        var changes: [String: [Change]] = [
            "id": [{ $0.id = "changed" }, { $0.id = respelled($0.id) }],
            "userID": [{ $0.userID += 1 }], "direction": [{ $0.direction = $0.direction == .incoming ? .outgoing : .incoming }],
            "transport": [{ $0.transport = .tcp }, { $0.transport = .udp }, { $0.transport = .icmp }],
            "remoteAddress": [{ $0.remoteAddress = "198.51.100.9" }, { $0.remoteAddress = respelled($0.remoteAddress) }],
            "remotePort": [{ $0.remotePort = 53 }, { $0.remotePort = 443 }, { $0.remotePort = 8_080 }, { $0.remotePort = nil }],
            "verifiedHostnames": Self.changes(of: \.verifiedHostnames), "suspectedHostnames": Self.changes(of: \.suspectedHostnames),
            "assertedHostname": Self.changes(of: \.assertedHostname), "connectName": Self.changes(of: \.connectName),
            "profileID": Self.changes(of: \.profileID), "loginSessionID": Self.changes(of: \.loginSessionID), "bootID": Self.changes(of: \.bootID),
            "isLocalNetwork": [{ $0.isLocalNetwork = true }, { $0.isLocalNetwork = false }, { $0.isLocalNetwork = nil }],
            "localPort": [{ $0.localPort = 1 }, { $0.localPort = nil }],
            "protocolNumber": [{ $0.protocolNumber = 17 }, { $0.protocolNumber = nil }],
            // From a step of the stored number to a whole second: the last places are lost on the way to milliseconds.
            "timestamp": [
                { $0.timestamp = Date(timeIntervalSinceReferenceDate: $0.timestamp.timeIntervalSinceReferenceDate.nextUp) }, later(by: 0.000_000_3),
                later(by: 0.000_001), later(by: 0.000_4), later(by: 0.001), later(by: 1)
            ]
        ]
        changes["process"] = identityChanges.values.flatMap { $0 }.map { change in { change(&$0.process) } }
        changes["helper"] =
            identityChanges.values.flatMap { $0 }.map { change in
                { flow in
                    guard var helper = flow.helper else { return }
                    change(&helper)
                    flow.helper = helper
                }
            } + [{ $0.helper = nil }, { $0.helper = ProcessIdentity(path: "/bin/helper") }]
        return changes
    }

    @Test("every field of a flow and of its program has changes to try")
    func everyFieldIsTried() {
        #expect(Set(Mirror(reflecting: Self.full).children.compactMap(\.label)) == Set(Self.changes.keys))
        #expect(Set(Mirror(reflecting: Self.full.process).children.compactMap(\.label)) == Set(Self.identityChanges.keys))
    }

    @Test("a repeated admission is accepted or refused as the encodings of the two flows would have it")
    func admissionsCompareAsTheirEncodingsDid() throws {
        var told = Set<String>()
        for base in Self.bases {
            #expect(FlowLedger.isSameAdmission(base, base))
            for (field, changes) in Self.changes {
                for (index, change) in changes.enumerated() {
                    var changed = base
                    change(&changed)
                    let before = try Self.encoding(base) == Self.encoding(changed)
                    #expect(FlowLedger.isSameAdmission(base, changed) == before, "\(field) \(index) of \(base.id)")
                    #expect(FlowLedger.isSameAdmission(changed, base) == before, "\(field) \(index) of \(base.id), the other way round")
                    if !before { told.insert(field) }
                }
            }
        }
        #expect(told == Set(Self.changes.keys), "every field has a change that is refused")
    }

    @Test("two connections are one question exactly when their encodings made them one, and then hash alike")
    func questionsCompareAsTheirEncodingsDid() throws {
        let evidence = Decision.filterDisabled(flowID: "")
        var joined = 0
        for base in Self.bases {
            for (field, changes) in Self.changes {
                for (index, change) in changes.enumerated() {
                    var changed = base
                    change(&changed)
                    for anyRun in [false, true] {
                        let first = FlowLedger.Question(flow: base, evidence: evidence, anyRun: anyRun)
                        let second = FlowLedger.Question(flow: changed, evidence: evidence, anyRun: anyRun)
                        let before = try Self.asked(base, anyRun: anyRun) == Self.asked(changed, anyRun: anyRun)
                        #expect((first == second) == before, "\(field) \(index) of \(base.id), any run \(anyRun)")
                        if first == second {
                            joined += 1
                            #expect(first.hashValue == second.hashValue, "\(field) \(index) of \(base.id), any run \(anyRun)")
                        }
                    }
                }
            }
        }
        #expect(joined > 0)
    }

    @Test("the rule that asked and what it hides tell questions apart")
    func theEvidenceCounts() {
        let evidence = Decision.filterDisabled(flowID: "")
        var ruled = evidence
        ruled.ruleID = "rule"
        var hidden = evidence
        hidden.hideFromMonitor = true
        let question = FlowLedger.Question(flow: Self.full, evidence: evidence)
        #expect(question == FlowLedger.Question(flow: Self.full, evidence: evidence))
        #expect(question != FlowLedger.Question(flow: Self.full, evidence: ruled) && question != FlowLedger.Question(flow: Self.full, evidence: hidden))
    }
}
