import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PolicyWireTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats
import TrafficStatsTestSupport

@testable import DaemonHost

/// A started host with its fakes, for the network, subscription, liveness and statistics topics of `DaemonRuntimeIntegrationTests`.
struct FeatureHost {
    var folder: URL
    var settings: DaemonSettings
    var runtime: DaemonRuntime
    var clock: TestClock
    var network: StubNetwork
    var source: FakePathSource
    var routers: FakeRouters
    var services: FakeNetworkServices
    var logins: FakeLoginSessions
    var keys: KeychainKeyProvider
    var listeners: ListenerOverride?
}

extension DaemonRuntimeIntegrationTests {
    var work: Profile { Profile(id: "work", name: "Work", mode: .silentDeny, priority: 1, networks: [NetworkMatch(wifiSSID: "Office")]) }
    var home: Profile {
        Profile(
            id: "home", name: "Home", mode: .silentAllow, priority: 0,
            networks: [NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01")])
    }

    func options(_ folder: URL, writers: [UInt32]? = nil, extra: ((inout [String: Any]) -> Void)? = nil) throws -> DaemonSettings {
        var json: [String: Any] = [
            "providerTeam": "A1B2C3D4E5", "providerBundleIdentifier": "local.openconnection.provider", "agentTeam": "A1B2C3D4E5",
            "agentBundleIdentifier": "local.openconnection.agent",
            "providerMachService": "local.openconnection.provider", "agentMachService": "local.openconnection.agent",
            "configurationPath": folder.appendingPathComponent("configuration.enc").path, "historyPath": folder.appendingPathComponent("history.enc").path,
            "keychainAccount": "master-v1", "keyIdentifier": "configuration-v1", "historySaveIntervalSeconds": 30
        ]
        if let writers { json["configurationWriterUserIDs"] = writers }
        extra?(&json)
        return try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// Builds a host. With `existing` the files of an earlier host are reused (a restart).
    func host(
        profiles: [Profile] = [], rules: [Rule] = [], settingsJSON: String? = nil, existing: FeatureHost? = nil, writers: [UInt32]? = nil,
        wifi: [String: String] = [:],
        liveness: (any ProcessLivenessChecking)? = nil, counter: (any GenerationCounterStore)? = nil, extra: ((inout [String: Any]) -> Void)? = nil,
        onHang: (@Sendable () -> Void)? = nil, start: Bool = true
    ) async throws -> FeatureHost {
        let folder = try existing?.folder ?? scratch.privateDirectory()
        let opts = try options(folder, writers: writers, extra: extra)
        let keys = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: FixedKeychain())
        if existing == nil {
            _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: keys)
                .save(Configuration(policy: Policy(rules: rules), profiles: profiles), keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
            if let settingsJSON {
                _ = try await EncryptedSettingsStore(url: URL(fileURLWithPath: opts.resolvedSettingsPath), keys: keys, keyIdentifier: opts.keyIdentifier).save(
                    Data(settingsJSON.utf8), expectedRevision: nil)
            }
        }
        let clock = existing?.clock ?? TestClock()
        let network = existing?.network ?? StubNetwork()
        let source = FakePathSource()
        let (routers, services) = (FakeRouters(["192.168.1.1": "10:00:00:00:00:01"]), FakeNetworkServices())
        var environment = HostEnvironment.testing(clock: clock, network: network)
        environment.networkSource = source
        environment.wifiNames = FakeWiFi(names: wifi)
        environment.routers = routers
        environment.networkServices = services
        let logins = FakeLoginSessions()
        environment.loginSessions = logins
        (environment.liveness, environment.onHang) = (liveness, onHang)
        environment.generationCounter = counter ?? InMemoryGenerationCounter()
        environment.originClassifier = FixedClientOrigin(.direct)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: keys, environment: environment)
        var result = FeatureHost(
            folder: folder, settings: opts, runtime: runtime, clock: clock, network: network, source: source, routers: routers,
            services: services, logins: logins, keys: keys, listeners: nil)
        if start {
            let listeners = try overrideListeners()
            try await runtime.start(listeners: listeners)
            result.listeners = listeners
        }
        return result
    }

    func connect(_ host: FeatureHost, receiver: (any AgentChangeReceiver)? = nil) throws -> NSXPCConnection {
        let listeners = try #require(host.listeners)
        return connection(listeners.agent.endpoint, listeners.agentPin, AgentRPC.self, receiver: receiver)
    }

    func wifi(_ gateway: String?, name: String = "en0") -> ObservedPath {
        ObservedPath(satisfied: true, interfaceName: name, interfaceKind: .wifi, gateway: gateway)
    }
}
