import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// The options each connection was asked for, in order.
final class SeenOptions: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [ConnectionOptions] = []
    func add(_ o: ConnectionOptions) { lock.withLock { list.append(o) } }
    var items: [ConnectionOptions] { lock.withLock { list } }
}

/// How the connection options become a pinned service connection.
struct ServiceConnectorTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    @Test("connection options come from flags then environment")
    func connectionOptionsComeFromFlagsThenEnvironment() async throws {
        let seenBox = SeenOptions()
        var env = makeEnvironment(service())
        env.connect = { o in
            seenBox.add(o)
            return FakeService()
        }
        env.environment = ["OPENCONNECTION_SERVICE": "env.service", "OPENCONNECTION_TEAM": "ABCDE12345"]
        _ = await CLI.run(["--bundle-id", "com.example.svc", "--timeout", "3", "--user-service", "restrictions"], env: env)
        let o = try #require(seenBox.items.first)
        #expect(o.serviceName == "env.service")
        #expect(o.team == "ABCDE12345")
        #expect(o.bundleIdentifier == "com.example.svc")
        #expect(o.timeoutSeconds == 3)
        #expect(!o.privileged)
        _ = await CLI.run(["--timeout", "99", "restrictions"], env: env)
    }

    /// Pins invariants.md X46: a flag beats its OPENCONNECTION_* variable, and the code-hash variable is read.
    @Test("flags beat the environment")
    func flagsBeatTheEnvironment() async throws {
        let seenBox = SeenOptions()
        var env = makeEnvironment(service())
        env.connect = { o in
            seenBox.add(o)
            return FakeService()
        }
        env.environment = ["OPENCONNECTION_SERVICE": "env.service", "OPENCONNECTION_TEAM": "ENVTEAM123", "OPENCONNECTION_BUNDLE_ID": "com.example.env"]
        _ = await CLI.run(["--service", "flag.service", "--team", "FLAGTEAM12", "restrictions"], env: env)
        let flagged = try #require(seenBox.items.last)
        #expect(flagged.serviceName == "flag.service")
        #expect(flagged.team == "FLAGTEAM12")
        #expect(flagged.bundleIdentifier == "com.example.env")
        env.environment = ["OPENCONNECTION_CODE_HASH": String(repeating: "ab", count: 20), "OPENCONNECTION_SERVICE": "hash.service"]
        _ = await CLI.run(["restrictions"], env: env)
        let hashed = try #require(seenBox.items.last)
        #expect(hashed.codeHash == String(repeating: "ab", count: 20))
        #expect(hashed.serviceName == "hash.service")
        #expect(hashed.team == nil)
        #expect(hashed.bundleIdentifier == nil)
    }

    /// Pins invariants.md X46: the copy in the app could be sent to another service by variables in the shell it runs in.
    @Test("the bundled copy ignores the environment, and a pin typed as a flag stops the installed default")
    func theBundledCopyIgnoresTheEnvironment() async throws {
        let seenBox = SeenOptions()
        var env = makeEnvironment(service())
        env.connect = { o in
            seenBox.add(o)
            return FakeService()
        }
        let installed = ConnectionOptions.installed(team: "ABCDE12345")
        env.installedService = installed
        let hash = String(repeating: "ab", count: 20)
        env.environment = [
            "OPENCONNECTION_SERVICE": "env.service", "OPENCONNECTION_TEAM": "ENVTEAM123", "OPENCONNECTION_BUNDLE_ID": "com.example.env",
            "OPENCONNECTION_CODE_HASH": hash
        ]
        _ = await CLI.run(["restrictions"], env: env)
        let own = try #require(seenBox.items.last)
        #expect(own.serviceName == installed.serviceName)
        #expect(own.team == "ABCDE12345")
        #expect(own.bundleIdentifier == installed.bundleIdentifier)
        #expect(own.codeHash == nil)
        _ = await CLI.run(["--service", "flag.service", "--code-hash", hash, "restrictions"], env: env)
        let typed = try #require(seenBox.items.last)
        #expect(typed.serviceName == "flag.service")
        #expect(typed.codeHash == hash)
        #expect(typed.team == nil, "the installed default is not added beside a named pin")
    }

    @Test("bundled copy uses the installed service only when nothing is named")
    func bundledCopyUsesTheInstalledServiceOnlyWhenNothingIsNamed() async throws {
        let seenBox = SeenOptions()
        var env = makeEnvironment(service())
        env.connect = { o in
            seenBox.add(o)
            return FakeService()
        }
        env.installedService = .installed(team: "ABCDE12345")
        _ = await CLI.run(["restrictions"], env: env)
        let installed = try #require(seenBox.items.first)
        #expect(installed.serviceName == "local.openconnection.policy.agent")
        #expect(installed.team == "ABCDE12345")
        #expect(installed.bundleIdentifier == "local.openconnection.daemon")
        #expect(throws: Never.self) { try ServiceConnector.makeConfiguration(installed) }
        _ = await CLI.run(["--service", "other.service", "restrictions"], env: env)
        let named = try #require(seenBox.items.last)
        #expect(named.serviceName == "other.service")
        #expect(named.team == nil, "a named service is never pinned to the installed one's identity")
    }

    @Test("missing pin is refused before connecting")
    func missingPinIsRefusedBeforeConnecting() {
        var o = ConnectionOptions()
        let noService = #expect(throws: CLIError.self) { try ServiceConnector.makeConfiguration(o) }
        #expect(noService?.message.contains("--service") == true)
        o.serviceName = "svc"
        let notPinned = #expect(throws: CLIError.self) { try ServiceConnector.makeConfiguration(o) }
        #expect(notPinned?.message.contains("pinned") == true)
        o.codeHash = "abc"
        #expect(throws: (any Error).self) { try ServiceConnector.makeConfiguration(o) }
        o.codeHash = String(repeating: "ab", count: 20)
        #expect(throws: Never.self) { try ServiceConnector.makeConfiguration(o) }
        o.codeHash = nil
        o.team = "ABCDE12345"
        o.bundleIdentifier = "com.example.svc"
        #expect(throws: Never.self) { try ServiceConnector.makeConfiguration(o) }
        o.team = "short"
        #expect(throws: (any Error).self) { try ServiceConnector.makeConfiguration(o) }
    }

    @Test("a mistyped hash is reported as such, also when no service is named")
    func mistypedHashIsReportedFirst() {
        var o = ConnectionOptions()
        o.codeHash = "12"
        #expect(throws: CLIError.usage("--code-hash needs 40 hex digits")) { try ServiceConnector.makeConfiguration(o) }
    }

    /// BUG-CLI-02 at the place it is read: a code hash is 40 ASCII hex digits. Other text is a usage error, not a crash, and a pair
    /// such as `+f` is refused rather than read as a byte.
    @Test("code hash must be forty ASCII hex digits")
    func codeHashMustBeFortyASCIIHexDigits() throws {
        #expect(try ServiceConnector.codeHashBytes(String(repeating: "ab", count: 20)).count == 20)
        for bad in [
            String(repeating: "a", count: 38) + "é", "+f" + String(repeating: "0", count: 38), String(repeating: "a", count: 39), ""
        ] {
            #expect(throws: CLIError.usage("--code-hash needs 40 hex digits"), "\(bad)") { try ServiceConnector.codeHashBytes(bad) }
        }
        var options = ConnectionOptions()
        options.serviceName = "local.openconnection.policy.agent"
        options.codeHash = String(repeating: "a", count: 38) + "é"
        #expect(throws: (any Error).self) { try ServiceConnector.makeConfiguration(options) }
    }
}
