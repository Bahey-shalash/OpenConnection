import CryptoKit
import Foundation
import Testing
@testable import PolicyCore

/// What a long list costs the service from its start on: in memory, and for one edit. A test that made the list in the same process would
/// measure what that left behind, so it takes two runs with a folder that the first one fills:
/// `OPENCONNECTION_SCALE=150000 OPENCONNECTION_SCALE_FOLDER=<folder> swift test -c release -Xswiftc -enable-testing --filter ListInForce`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPENCONNECTION_SCALE_FOLDER"] != nil))
struct ListInForceScaleTests {
    private struct Keys: ConfigurationKeyProvider {
        func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: Data(repeating: 1, count: 32)) }
    }
    /// What macOS charges this process for, in MiB.
    private static var footprint: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Double(info.phys_footprint) / 1_048_576
    }
    /// What is allocated and not given back, in MiB: without the pages that reading the file left dirty.
    private static var heap: Double {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Double(statistics.size_in_use) / 1_048_576
    }
    private static func say(_ what: String, since start: ContinuousClock.Instant) { print("in force: \(what) \(ContinuousClock.now - start)") }

    @Test("a stored list in force: memory, one edit and the save after it")
    func aStoredListInForce() async throws {
        let environment = ProcessInfo.processInfo.environment
        let count = environment["OPENCONNECTION_SCALE"].flatMap(Int.init) ?? 150_000
        let folder = URL(fileURLWithPath: try #require(environment["OPENCONNECTION_SCALE_FOLDER"]))
        let file = folder.appending(path: "configuration.enc")
        guard FileManager.default.fileExists(atPath: file.path) else {
            let rules = BlocklistParser.rules(for: (0..<count).map { "r\($0).g\($0 % 257).bench.test" }, groupID: "list")
            let policy = Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)])
            try await EncryptedConfigurationStore(url: file, keys: Keys()).save(Configuration(policy: policy), keyIdentifier: "k", expectedRevision: nil)
            return
        }
        let before = (footprint: Self.footprint, heap: Self.heap)
        var start = ContinuousClock.now
        let store = EncryptedConfigurationStore(url: file, keys: Keys())
        let stored = try #require(try await store.load())
        Self.say("load", since: start)
        // As the service keeps it: what is stored, the engine's index and the DNS table.
        start = .now
        let saved = try stored.configuration.validated()
        let inForce = try PolicyValidator.validate(saved.configuration.policy, options: PolicyEngine.Options())
        inForce.prepare()
        let engine = PolicyEngine(compiled: inForce)
        let matcher = DNSBlockMatcher(engine: engine)
        Self.say("validate and index", since: start)
        malloc_zone_pressure_relief(nil, 0)
        print("in force: heap \(Self.heap - before.heap) MiB, footprint \(Self.footprint - before.footprint) MiB")

        var edited = saved.configuration
        edited.policy.rules.append(Rule(id: UUID().uuidString, action: .allow, destination: Destination(.host, "a.example")))
        for _ in 0..<3 {
            start = .now
            let next = try edited.validated()
            let compiled = try PolicyValidator.validate(next.configuration.policy, options: PolicyEngine.Options())
            compiled.prepare()
            withExtendedLifetime(DNSBlockMatcher(compiled: compiled)) { Self.say("one edit", since: start) }
        }
        start = .now
        try await store.save(edited, keyIdentifier: "k", expectedRevision: stored.revision)
        Self.say("save after it", since: start)
        withExtendedLifetime((engine, matcher)) {}
    }
}
