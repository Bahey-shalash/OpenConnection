import Clocks
import FileSystemPort
import Foundation
import GeoLookup
import GroupMembershipPort
import HTTPTransport
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import SubscriptionUpdater
import TrafficStats

/// What a caller can read about a host: its configuration, whether its listeners are up, whether it is stopping, and the health of its stores.
public struct HostStatus: Sendable {
    public let configurationRevision: UInt64
    public let activeProfileID: String?
    public let listenersActive: Bool
    public let stoppingOrStopped: Bool
    /// Health of the traffic statistics store: "ok", "rollback-detected" or "unavailable". The firewall keeps running
    /// when it is not "ok"; statistics stop being recorded and answered.
    public let statistics: TrafficStoreStatus
    /// Geolocation database: nil when switched off; otherwise the installed dataset, the last good one and the last update attempt.
    public let geo: GeoState?
}

/// Replaces the Mach-service listeners and settings-derived pins, so the whole host can be exercised in-process
/// with anonymous listeners. Production never passes this.
public struct ListenerOverride: Sendable {
    private let agentReference: XPCListenerReference
    private let providerReference: XPCListenerReference
    private let lifecycleReference: XPCListenerReference?
    public var agent: NSXPCListener { agentReference.listener }
    public var provider: NSXPCListener { providerReference.listener }
    public var lifecycle: NSXPCListener? { lifecycleReference?.listener }
    public let agentPin: PeerCodePin
    public let providerPin: PeerCodePin
    public let lifecyclePin: PeerCodePin?
    public init(
        agent: NSXPCListener, provider: NSXPCListener, agentPin: PeerCodePin, providerPin: PeerCodePin, lifecycle: NSXPCListener? = nil,
        lifecyclePin: PeerCodePin? = nil
    ) {
        agentReference = XPCListenerReference(listener: agent)
        providerReference = XPCListenerReference(listener: provider)
        lifecycleReference = lifecycle.map { XPCListenerReference(listener: $0) }
        self.agentPin = agentPin
        self.providerPin = providerPin
        self.lifecyclePin = lifecyclePin
    }
}

/// The host's ports and seams. The process's composition root (`main.swift`) builds the five live adapters once and passes them here;
/// tests pass fakes. `prepare` builds every collaborator on these and passes them explicitly: no constructor on the host's path falls back
/// to a live default of its own.
public struct HostEnvironment: Sendable {
    /// The one clock: prompt deadlines, rule lifetimes, schedules, timestamps and every timeout or delay of the host.
    public var clock: any WallClock
    /// Every file the host itself reads, checks or writes (the storage boundary, the stores of history, statistics, subscriptions and
    /// geolocation, and the geolocation download).
    public var fileSystem: any FileSystem
    /// The one HTTPS transport, for the online lists and the geolocation download. Requests carry no user agent of their own unless the
    /// caller sets one (the geolocation download does), so the transport's is the online lists'.
    public var transport: any HTTPTransport
    /// The Security boundary behind every decision about who a process is.
    public var codeSigning: any CodeSigningInspecting
    /// Who is in the macOS `admin` group: the configuration writers when the settings list no `configurationWriterUserIDs`.
    public var groupMembership: any GroupMembership
    /// The online-list fetcher. Default: `HTTPSFetcher` over `transport`.
    public var fetcher: (any SubscriptionFetching)?
    /// Network discovery seams. Default: `NWPathMonitor`, CoreWLAN, the kernel's neighbour table and the dynamic store.
    public var networkSource: (any NetworkPathSource)?
    public var wifiNames: (any WiFiNetworkNaming)?
    public var routers: (any RouterIdentifying)?
    public var networkServices: (any NetworkServiceSource)?
    /// Who is logged in. Default: the dynamic store.
    public var loginSessions: (any LoginSessionSource)?
    /// Decides whether a prompt's process has ended. Default: the audit-token check.
    public var liveness: (any ProcessLivenessChecking)?
    /// Anti-rollback counter for the statistics. Default: from the daemon settings (outside the directory when configured).
    public var generationCounter: (any GenerationCounterStore)?
    /// Decides whether a client runs under a terminal or a scripting host. Default: the process-ancestry check.
    public var originClassifier: (any ClientOriginClassifying)?
    /// Called after a successful key rotation with the new configuration key identifier, to record it in the daemon's own settings file
    /// (the production entry point does). If it throws, the service rolls the rotation back.
    public var persistConfigurationKey: (@Sendable (String) async throws -> Void)?
    /// Makes macOS forget the names it has looked up, called when the DNS proxy comes on or took over changed rules (`SystemNameCache`).
    /// nil leaves the system alone.
    public var forgetSystemNames: (@Sendable () -> Void)?
    /// Downloader for the geolocation database. Default: `HTTPGeoDownloader` over `transport`, from the DB-IP download host only.
    public var geoDownloader: (any GeoDownloading)?
    /// Delay before the first geolocation check after start, and the gap between checks (seconds).
    /// Defaults: `HostPolicy.geoStartDelay` and `HostPolicy.geoCheckInterval`.
    public var geoStartDelay: TimeInterval?
    public var geoCheckInterval: TimeInterval?
    /// Geolocation update limits; tests lower the plausibility floors.
    public var geoPolicy: GeoUpdatePolicy?
    /// What the starts before this one ended with, and so how carefully the host loads its files. nil: an ordinary start.
    public var starts: StartGuard?
    /// Called on a thread of its own when the coordinator does not answer any more (`HangWatch`). nil: nobody watches.
    public var onHang: (@Sendable () -> Void)?
    public init(
        clock: any WallClock, fileSystem: any FileSystem, transport: any HTTPTransport, codeSigning: any CodeSigningInspecting,
        groupMembership: any GroupMembership, fetcher: (any SubscriptionFetching)? = nil,
        networkSource: (any NetworkPathSource)? = nil, wifiNames: (any WiFiNetworkNaming)? = nil, routers: (any RouterIdentifying)? = nil,
        networkServices: (any NetworkServiceSource)? = nil, loginSessions: (any LoginSessionSource)? = nil,
        liveness: (any ProcessLivenessChecking)? = nil,
        generationCounter: (any GenerationCounterStore)? = nil, originClassifier: (any ClientOriginClassifying)? = nil,
        persistConfigurationKey: (@Sendable (String) async throws -> Void)? = nil,
        forgetSystemNames: (@Sendable () -> Void)? = nil, geoDownloader: (any GeoDownloading)? = nil, geoStartDelay: TimeInterval? = nil,
        geoCheckInterval: TimeInterval? = nil, geoPolicy: GeoUpdatePolicy? = nil
    ) {
        self.fileSystem = fileSystem
        self.transport = transport
        self.codeSigning = codeSigning
        self.groupMembership = groupMembership
        self.geoDownloader = geoDownloader
        self.geoStartDelay = geoStartDelay
        self.geoCheckInterval = geoCheckInterval
        self.geoPolicy = geoPolicy
        self.persistConfigurationKey = persistConfigurationKey
        self.forgetSystemNames = forgetSystemNames
        self.clock = clock
        self.fetcher = fetcher
        self.networkSource = networkSource
        self.wifiNames = wifiNames
        self.routers = routers
        self.networkServices = networkServices
        self.loginSessions = loginSessions
        self.liveness = liveness
        self.generationCounter = generationCounter
        self.originClassifier = originClassifier
    }
}
