import Foundation
import Observation
import AgentClient
import Clocks
import PolicyCore
import PolicyWire

/// Configuration and connection state for the pinned policy service. Replaces the earlier prompt-owning workspace:
/// prompts now go to `AlertCoordinator` and history to `MonitorFeed` through the clients this object publishes.
@MainActor @Observable public final class ServiceConnection {
    public var serviceName = ""
    public var developerTeam = ""
    public var serviceBundleIdentifier = ""
    public var useExactDevelopmentHash = false
    public var developmentHash = ""
    public var privilegedService = true
    public private(set) var status = tr("This copy of OpenConnection does not know a background service of its own.")
    public private(set) var busy = false
    public private(set) var authenticated = false
    public private(set) var principalDescription: String?
    /// Audit-session identifier of the authenticated principal, as used in login-session lifetimes.
    public private(set) var sessionID: String?
    /// UID of the authenticated principal.
    public private(set) var userID: UInt32?
    /// A request failed and the connection is being re-established. The app keeps showing the service's last state until it is back.
    public internal(set) var reconnecting = false
    /// Called with the authenticated client, or nil after disconnect.
    public var onClient: ((AgentClient?) -> Void)?
    /// Once a poll, with the questions that wait in the service: the poll asks for them to see that it is there, and nobody asks again.
    public var onPoll: (([AlertRequest]) async -> Void)?
    /// Seconds until the next poll, asked before each wait.
    var pollInterval: () -> TimeInterval = { 2 }
    private var pause: Task<Void, any Error>?
    /// A poll was asked for that no round has begun after.
    private var wanted = false
    private var client: AgentClient?
    private var polling: Task<Void, Never>?
    private var generation = UUID()

    /// After a failed request, connect again every few seconds (the service restarts after an update). Set by `useInstalledService`.
    public var reconnectAutomatically = false
    public var retryDelay: TimeInterval = 3
    /// macOS starts a service that ended again within a second, so the first try comes soon.
    static let firstRetryDelay: TimeInterval = 0.5
    /// A service that stays away is tried less often after the first tries. Still well within the half minute a question waits.
    static let quickRetries = 20, slowRetryDelay: TimeInterval = 10
    private var retries = 0
    /// Called when the installed service has stayed away for a minute, and every half hour from then on.
    @ObservationIgnored var onSilence: (() async -> Void)?
    static func isSilence(afterTries tries: Int) -> Bool { tries >= quickRetries && (tries - quickRetries) % 180 == 0 }
    func pause(afterTries tries: Int) -> TimeInterval {
        if tries == 1 { return min(retryDelay, Self.firstRetryDelay) }
        return tries > Self.quickRetries ? max(retryDelay, Self.slowRetryDelay) : retryDelay
    }
    private let clock: any WallClock

    public init(clock: any WallClock = SystemClock()) { self.clock = clock }
    public var configured: Bool { (try? configuration()) != nil }

    /// The policy service an installer registers next to this app (`FirstRunSetup` in daemon-host), pinned to
    /// `team`, the team that signed this app. Returns false and changes nothing for a missing or malformed team.
    @discardableResult public func useInstalledService(team: String) -> Bool {
        guard team.utf8.count == 10, team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return false }
        serviceName = ServiceNames.agentMachService
        developerTeam = team
        serviceBundleIdentifier = ServiceNames.daemonBundleIdentifier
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
            // Over the UTF-8 bytes: 40 bytes can be fewer, and an odd number of, characters, which would run past the end.
            let digits = Array(hex.utf8)
            guard digits.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                throw AgentClientError.invalidConfiguration
            }
            var bytes: [UInt8] = []
            for start in stride(from: 0, to: digits.count, by: 2) {
                guard let byte = UInt8(String(decoding: digits[start..<start + 2], as: UTF8.self), radix: 16) else {
                    throw AgentClientError.invalidConfiguration
                }
                bytes.append(byte)
            }
            pin = try .codeDirectoryHash(Data(bytes))
        } else {
            pin = try .developer(team: developerTeam, bundleIdentifier: serviceBundleIdentifier)
        }
        return try AgentServiceConfiguration(serviceName: serviceName, peerPin: pin, privileged: privilegedService)
    }

    public func connect() {
        disconnect()
        start()
    }
    private func start() {
        do {
            let next = try AgentClient(configuration: configuration())
            client = next
            let activeGeneration = generation
            next.onLost = { [weak self] in Task { @MainActor in self?.pollSoon() } }
            status = tr("Connecting…")
            busy = true
            polling = Task { [weak self, clock] in
                var first = true
                while !Task.isCancelled {
                    guard let self, self.generation == activeGeneration else { return }
                    self.wanted = false
                    do {
                        let prompts = try await next.fetchPrompts()
                        guard self.generation == activeGeneration else { return }
                        if !self.authenticated {
                            self.authenticated = true
                            self.retries = 0
                            self.sessionID = next.principal.sessionID
                            self.userID = next.principal.userID
                            self.principalDescription = tr("User %lld · %@", Int(next.principal.userID), next.principal.sessionID)
                            self.status = tr("Connected as %@", self.principalDescription ?? "")
                            self.reconnecting = false
                            self.onClient?(next)
                        }
                        self.busy = false
                        await self.onPoll?(prompts.map(AlertRequest.init(prompt:)))
                    } catch {
                        guard self.generation == activeGeneration else { return }
                        let was = self.authenticated
                        self.authenticated = false
                        self.busy = false
                        self.reconnecting = self.reconnectAutomatically
                        self.onClient?(nil)
                        guard self.reconnectAutomatically else {
                            self.status = tr(
                                "%@ Connect again once that is solved.", errorText(error))
                            return
                        }
                        self.status =
                            was
                            ? tr("Lost the background service; reconnecting…")
                            : tr("%@ Trying again…", errorText(error))
                        self.retries += 1
                        // On its own: the service answers only if the tries go on.
                        if Self.isSilence(afterTries: self.retries), let onSilence = self.onSilence { Task { await onSilence() } }
                        do { try await clock.sleep(for: self.pause(afterTries: self.retries)) } catch { return }
                        guard self.generation == activeGeneration else { return }
                        self.tearDown()
                        self.start()
                        return
                    }
                    first = false
                    guard await self.waitForNextPoll() else { return }
                }
                _ = first
            }
        } catch {
            status = errorText(error)
            busy = false
            if reconnecting {
                reconnecting = false
                onClient?(nil)
            }
        }
    }
    /// Ends the wait for the next poll: a window that shows live numbers opened, or the service went away.
    func pollSoon() {
        wanted = true
        pause?.cancel()
    }
    /// False when the connection was ended meanwhile.
    func waitForNextPoll() async -> Bool {
        // Asked for while a poll was running: what that one read may be older than the reason.
        if wanted {
            wanted = false
            return !Task.isCancelled
        }
        // The slow poll of a quiet app may share a wakeup with something else.
        let pause = Task { [clock, seconds = pollInterval()] in
            try await clock.sleep(untilUptime: clock.uptime() + seconds, tolerance: seconds > 5 ? seconds / 10 : 0)
        }
        self.pause = pause
        await withTaskCancellationHandler {
            _ = await pause.result
        } onCancel: {
            pause.cancel()
        }
        return !Task.isCancelled
    }
    public func disconnect() {
        let wasReconnecting = reconnecting
        reconnecting = false
        let was = tearDown()
        status = tr("Disconnected. Your rules keep working without this app.")
        if was || wasReconnecting { onClient?(nil) }
    }
    /// Stops the poll and drops the client. Returns whether the connection was authenticated.
    @discardableResult private func tearDown() -> Bool {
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
        return was
    }
}
