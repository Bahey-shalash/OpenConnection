import Foundation
import HTTPTransport
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import SubscriptionUpdater

@testable import DaemonHost

/// Does something else while a request is under way, such as the person removing the list, and then answers as `base` does.
final class InterruptedTransport: HTTPTransport {
    let base: any HTTPTransport
    let meanwhile = LockedBox<(@Sendable () async throws -> Void)?>(nil)
    init(_ base: any HTTPTransport) { self.base = base }

    func get(_ request: HTTPRequest, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPResponse {
        do { try await meanwhile.value?() } catch is CancellationError {
            throw .cancelled
        } catch { throw .transport("the change during the download failed: \(error)") }
        return try await base.get(request, limits: limits)
    }

    func download(_ request: HTTPRequest, to destination: URL, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPDownload {
        try await base.download(request, to: destination, limits: limits)
    }
}

/// A prepared host with no listeners and an online-list scheduler and manager, for the suites of those two types.
struct SubscriptionHost {
    var folder: URL
    var runtime: DaemonRuntime
    var settings: DaemonSettings
    var network: StubNetwork
    var clock: TestClock
    /// Its `meanwhile` runs during each download.
    var transport: InterruptedTransport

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
        let clock = TestClock()
        let transport = InterruptedTransport(network.transport)
        var environment = HostEnvironment.quiet(clock: clock, network: network)
        environment.transport = transport
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment)
        return SubscriptionHost(folder: folder, runtime: runtime, settings: settings, network: network, clock: clock, transport: transport)
    }
}
