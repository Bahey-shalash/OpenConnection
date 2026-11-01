import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import SubscriptionUpdater

@testable import DaemonHost

/// A prepared host with no listeners and an online-list scheduler and manager, for the suites of those two types.
struct SubscriptionHost {
    var folder: URL
    var runtime: DaemonRuntime
    var settings: DaemonSettings
    var network: StubNetwork

    static let descriptor = SubscriptionDescriptor(
        id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateIntervalSeconds: 3600)

    static func make(in scratch: ScratchFolder) async throws -> SubscriptionHost {
        let folder = try scratch.privateDirectory()
        let settings = DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: folder.appendingPathComponent("configuration.enc").path,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1")
        let keys = try KeychainKeyProvider(account: settings.keychainAccount, keyIdentifier: settings.keyIdentifier, backend: FixedKeychain())
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: keys)
            .save(Configuration(policy: Policy(rules: [])), keyIdentifier: settings.keyIdentifier, expectedRevision: nil)
        let network = StubNetwork()
        let environment = HostEnvironment.quiet(network: network)
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment)
        return SubscriptionHost(folder: folder, runtime: runtime, settings: settings, network: network)
    }
}
