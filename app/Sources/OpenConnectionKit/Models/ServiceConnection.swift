import Foundation
import Observation
import AgentClient
import PolicyCore
import PolicyService

/// Configuration and connection state for the pinned policy service. Replaces the earlier prompt-owning workspace:
/// prompts now go to `AlertCoordinator` and history to `MonitorModel` through the clients this object publishes.
@MainActor @Observable public final class ServiceConnection {
    public var serviceName = ""
    public var developerTeam = ""
    public var serviceBundleIdentifier = ""
    public var useExactDevelopmentHash = false
    public var developmentHash = ""
    public var privilegedService = true
    public private(set) var status = "Not configured. No policy daemon has been deployed."
    public private(set) var busy = false
    public private(set) var authenticated = false
    public private(set) var principalDescription: String?
    /// Audit-session identifier of the authenticated principal, as used in login-session lifetimes.
    public private(set) var sessionID: String?
    /// UID of the authenticated principal.
    public private(set) var userID: UInt32?
    /// Called with the authenticated client, or nil after disconnect.
    public var onClient: ((AgentClient?) -> Void)?
    public var onPoll: (() async -> Void)?
    private var client: AgentClient?
    private var polling: Task<Void, Never>?
    private var generation = UUID()

    /// After a failed request, connect again every few seconds (the service restarts after an update). Set by `useInstalledService`.
    public var reconnectAutomatically = false
    public var retryDelay: Duration = .seconds(3)

    public init() {}
    public var configured: Bool { (try? configuration()) != nil }

    /// The policy service an installer registers next to this app (`deployment/Config/DaemonSettings.template.json`), pinned to
    /// `team`, the team that signed this app. Returns false and changes nothing for a missing or malformed team.
    @discardableResult public func useInstalledService(team: String) -> Bool {
        guard team.utf8.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return false }
        serviceName = "local.openconnection.policy.agent"
        developerTeam = team
        serviceBundleIdentifier = "local.openconnection.daemon"
        useExactDevelopmentHash = false
        privilegedService = true
        reconnectAutomatically = true
        return true
    }
    /// The signing team the build wrote into Info.plist (`OpenConnectionSigningTeam`); nil for an unsigned build.
    public static func signingTeam(of bundle: Bundle = .main) -> String? {
        (bundle.object(forInfoDictionaryKey: "OpenConnectionSigningTeam") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    func configuration() throws -> AgentServiceConfiguration {
        let pin: PeerCodePin
        if useExactDevelopmentHash {
            let hex = developmentHash.trimmingCharacters(in: .whitespacesAndNewlines)
            guard hex.utf8.count == 40 else { throw AgentClientError.invalidConfiguration }
            var bytes: [UInt8] = []
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let byte = UInt8(hex[index..<next], radix: 16) else { throw AgentClientError.invalidConfiguration }
                bytes.append(byte)
                index = next
            }
            pin = try .codeDirectoryHash(Data(bytes))
        } else {
            pin = try .developer(team: developerTeam, bundleIdentifier: serviceBundleIdentifier)
        }
        return try AgentServiceConfiguration(serviceName: serviceName, peerPin: pin, privileged: privilegedService)
    }

    public func connect() {
        disconnect()
        do {
            let next = try AgentClient(configuration: configuration())
            client = next
            let activeGeneration = generation
            status = "Connecting to configured service…"
            busy = true
            polling = Task { [weak self] in
                var first = true
                while !Task.isCancelled {
                    guard let self, self.generation == activeGeneration else { return }
                    do {
                        _ = try await next.fetchPrompts()
                        guard self.generation == activeGeneration else { return }
                        if !self.authenticated {
                            self.authenticated = true
                            self.sessionID = next.principal.sessionID
                            self.userID = next.principal.userID
                            self.principalDescription = "UID \(next.principal.userID) · \(next.principal.sessionID)"
                            self.status = "Authenticated user-agent service · \(self.principalDescription!). This does not prove filter activation."
                            self.onClient?(next)
                        }
                        self.busy = false
                        await self.onPoll?()
                    } catch {
                        guard self.generation == activeGeneration else { return }
                        let was = self.authenticated
                        self.authenticated = false
                        self.busy = false
                        self.onClient?(nil)
                        guard self.reconnectAutomatically else {
                            self.status = "Service request failed: \(error). Reconnect after resolving deployment or identity configuration."
                            return
                        }
                        self.status = was ? "Lost the policy service; reconnecting…" : "Policy service not reachable (\(error)); retrying…"
                        do { try await Task.sleep(for: self.retryDelay) } catch { return }
                        guard self.generation == activeGeneration else { return }
                        self.connect()
                        return
                    }
                    first = false
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
                _ = first
            }
        } catch {
            status = "Configuration rejected: \(error)"
            busy = false
        }
    }
    public func disconnect() {
        generation = UUID()
        polling?.cancel()
        polling = nil
        client?.disconnect()
        client = nil
        let was = authenticated
        authenticated = false
        busy = false
        principalDescription = nil
        sessionID = nil
        userID = nil
        status = "Disconnected. Live filtering status is unavailable."
        if was { onClient?(nil) }
    }
}
