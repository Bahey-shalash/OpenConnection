import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// The log categories an administrator changes and what the policy decisions write, both on the shared `ServiceLog`. The tests set its
/// levels or its sink and restore them in `defer`, so the suite is serialized; no other suite touches them.
@Suite(.tags(.integration), .serialized)
struct ServiceLogIntegrationTests {
    @Test("log categories can be inspected and changed by an administrator only")
    func logCategoriesCanBeInspectedAndChangedByAnAdministratorOnly() async throws {
        let log = ServiceLog.shared
        let saved = Dictionary(uniqueKeysWithValues: LogCategory.allCases.map { ($0, log.level(of: $0)) })
        defer { for (category, level) in saved { log.setLevel(level, for: category) } }
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let listed = try await h.agentDecode([LogCategoryInfo].self, agent) { $0.logCategories(withReply: $1) }
        #expect(Set(listed.map(\.name)) == Set(["policy", "prompts", "dns", "filter", "subscriptions", "statistics", "config", "ipc"]))
        #expect(listed.allSatisfy { $0.subsystem == "local.openconnection" })
        let set = try WireCoding.encoder.encode(LogCategoryChange(name: "dns", level: .debug))
        let changed = try await h.agentDecode([LogCategoryInfo].self, agent) { $0.setLogCategory(payload: set, withReply: $1) }
        #expect(changed.first { $0.name == "dns" }?.level == .debug)
        #expect(log.level(of: .dns) == .debug)
        #expect(log.level(of: .policy) == saved[.policy])
        let all = try WireCoding.encoder.encode(LogCategoryChange(name: "*", level: .off))
        _ = try await h.agentCall(agent) { $0.setLogCategory(payload: all, withReply: $1) }
        #expect(LogCategory.allCases.allSatisfy { log.level(of: $0) == .off })
        let unknown = try WireCoding.encoder.encode(LogCategoryChange(name: "nope", level: .info))
        await expectFailure(.invalid("Unknown log category")) { _ = try await h.agentCall(agent) { $0.setLogCategory(payload: unknown, withReply: $1) } }
        let standard = try await ServiceHarness.make(writers: [geteuid() &+ 1])
        defer { Task { await standard.shutdown() } }
        let other = standard.connectAgent()
        await expectFailure(.unauthorized) { _ = try await standard.agentCall(other) { $0.logCategories(withReply: $1) } }
        await expectFailure(.unauthorized) { _ = try await standard.agentCall(other) { $0.setLogCategory(payload: set, withReply: $1) } }
    }

    @Test("policy decisions are logged with the address only in the detail")
    func policyDecisionsAreLoggedWithTheAddressOnlyInTheDetail() async throws {
        let log = ServiceLog.shared
        let saved = log.level(of: .policy)
        defer {
            log.setLevel(saved, for: .policy)
            log.setSink(nil)
        }
        let seen = GuardedValue<[(LogCategory, LogLevel, String, String?)]>([])
        log.setSink { c, l, m, d in seen.mutate { $0.append((c, l, m, d)) } }
        log.setLevel(.debug, for: .policy)
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow-all", action: .allow)])
        defer { Task { await h.shutdown() } }
        let flow = try await h.admit(h.connectProvider(), address: "203.0.113.77")
        #expect(flow.evaluation.decision?.action == .allow)
        let entries = seen.value.filter { $0.0 == .policy }
        #expect(!entries.isEmpty)
        #expect(entries.allSatisfy { !$0.2.contains("203.0.113.77") }, "addresses never appear in the public message text")
        #expect(entries.contains { $0.3?.contains("203.0.113.77") == true })
    }
}
