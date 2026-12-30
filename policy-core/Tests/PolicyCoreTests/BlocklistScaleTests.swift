import Foundation
import Testing
@testable import PolicyCore

/// Lists of the size people use. Off by default because the numbers need a release build:
/// `OPENCONNECTION_SCALE=150000 swift test -c release -Xswiftc -enable-testing --filter BlocklistScale`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENCONNECTION_SCALE"] != nil), .serialized)
struct BlocklistScaleTests {
    private let count = ProcessInfo.processInfo.environment["OPENCONNECTION_SCALE"].flatMap(Int.init) ?? 150_000

    private func measured<Value>(_ what: String, _ work: () throws -> Value) rethrows -> Value {
        let start = ContinuousClock.now
        let value = try work()
        print("scale \(count): \(what) \(ContinuousClock.now - start)")
        return value
    }
    /// The median and the slowest 1 % of single questions.
    private func latencies(_ what: String, _ questions: Int, _ ask: (Int) -> Void) {
        var times = (0..<questions).map { number in
            let start = ContinuousClock.now
            ask(number)
            return ContinuousClock.now - start
        }
        times.sort()
        print("scale \(count): \(what) p50 \(times[questions / 2]) p99 \(times[questions * 99 / 100]) max \(times[questions - 1])")
    }
    private func name(_ number: Int) -> String { "r\(number).g\(number % 257).bench.test" }

    @Test("a list of names: reading, compiling, both matchers, and right answers")
    func aListOfNames() throws {
        let text = Data((0..<count).map { ($0 % 10 == 0 ? "||\(name($0))^" : name($0)) + "\n" }.joined().utf8)
        let parsed = try measured("read") { try BlocklistParser.parse(text) }
        #expect(parsed.domains.count == count)
        let policy = Policy(rules: BlocklistParser.rules(from: parsed, groupID: "list"), groups: [RuleGroup(id: "list", isBlocklist: true)], mode: .silentAllow)
        let compiled = try measured("validate and index") {
            let compiled = try PolicyValidator.validate(policy, options: PolicyEngine.Options())
            compiled.prepare()
            return compiled
        }
        let matcher = measured("DNS matcher") { DNSBlockMatcher(compiled: compiled) }
        var engine = PolicyEngine(compiled: compiled)
        var wrong = 0
        let now = Date(timeIntervalSince1970: 100)
        func asked(_ number: Int) -> (String, Bool) {
            let entry = (number * 7_919) % count
            return switch number % 4 {
            case 0: (name(entry), true)
            case 1: ("x.y." + name(entry), true)
            case 2: ("other" + name(entry), false)
            default: (name(count + entry), false)
            }
        }
        latencies("DNS question", 10_000) { number in
            let (name, listed) = asked(number)
            if (matcher.decision(name: name, process: nil, now: now) != nil) != listed { wrong += 1 }
        }
        latencies("connection", 10_000) { number in
            let (name, listed) = asked(number)
            if (engine.evaluate(PolicyEngineTests().flow(host: name, id: "f\(number)")).action == .deny) != listed { wrong += 1 }
        }
        #expect(wrong == 0)
    }

    @Test("a list of networks: a connection finds its own")
    func aListOfNetworks() throws {
        let rules = (0..<count).map { number in
            var rule = Rule(id: "n\(number)", action: .deny, destination: Destination(.cidr, "\(1 + (number >> 16)).\(number >> 8 & 255).\(number & 255).0/24"))
            rule.groupID = "list"
            return rule
        }
        let policy = Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)], mode: .silentAllow)
        var engine = try measured("networks: validate and index") {
            let compiled = try PolicyValidator.validate(policy, options: PolicyEngine.Options())
            compiled.prepare()
            return PolicyEngine(compiled: compiled)
        }
        latencies("networks: connection", 5_000) { number in
            let entry = (number * 7_919) % count
            let address = number % 2 == 0 ? "\(1 + (entry >> 16)).\(entry >> 8 & 255).\(entry & 255).9" : "203.0.113.5"
            #expect(engine.evaluate(PolicyEngineTests().flow(address, id: "f\(number)")).action == (number % 2 == 0 ? .deny : .allow))
        }
    }
}
