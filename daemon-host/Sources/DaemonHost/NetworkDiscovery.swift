import Clocks
import Foundation
import Network
import Synchronization
import CoreWLAN
import PolicyCore
import PolicyService
import PolicyWire

// Network discovery for automatic profile switching. Original design. The OS is behind two small protocols so tests drive
// the whole path with fakes; nothing here touches a real network.

/// What the OS reported about the current default route, before the Wi-Fi name is added.
public struct ObservedPath: Sendable, Equatable {
    public enum Kind: String, Sendable { case wifi, wired, cellular, loopback, other }
    public var satisfied: Bool
    public var interfaceName: String?
    public var interfaceKind: Kind?
    /// Numeric default gateway.
    public var gateway: String?
    public init(satisfied: Bool, interfaceName: String? = nil, interfaceKind: Kind? = nil, gateway: String? = nil) {
        self.satisfied = satisfied
        self.interfaceName = interfaceName
        self.interfaceKind = interfaceKind
        self.gateway = gateway
    }
}

public protocol NetworkPathSource: Sendable {
    /// Starts reporting. The handler may be called from any queue, once at start and then on every change. Calling
    /// `start` again replaces the handler.
    func start(_ handler: @escaping @Sendable (ObservedPath) -> Void)
    func cancel()
}
public protocol WiFiNetworkNaming: Sendable {
    /// The Wi-Fi network name of that interface (or the first Wi-Fi interface), nil when unavailable.
    func ssid(forInterface name: String?) -> String?
}

/// `NWPathMonitor`. The gateway and interface come from the monitor's current path: the first available interface that the
/// path says it uses, and the first IP gateway. VPNs are not named here (`SystemNetworkServices`).
public final class SystemNetworkPathSource: NetworkPathSource {
    private let monitor = Mutex<NWPathMonitor?>(nil)
    private let queue = DispatchQueue(label: "local.openconnection.network-path")
    public init() {}
    public func start(_ handler: @escaping @Sendable (ObservedPath) -> Void) {
        cancel()
        let fresh = NWPathMonitor()
        fresh.pathUpdateHandler = { path in handler(Self.observed(path)) }
        monitor.withLock { $0 = fresh }
        fresh.start(queue: queue)
    }
    public func cancel() {
        monitor.withLock { current in
            current?.cancel()
            current = nil
        }
    }

    static func observed(_ path: NWPath) -> ObservedPath {
        let usable = path.status == .satisfied
        let used = path.availableInterfaces.first { path.usesInterfaceType($0.type) } ?? path.availableInterfaces.first
        let kind: ObservedPath.Kind?
        switch used?.type {
        case .wifi?: kind = .wifi
        case .wiredEthernet?: kind = .wired
        case .cellular?: kind = .cellular
        case .loopback?: kind = .loopback
        case .other?: kind = .other
        case nil: kind = nil
        @unknown default: kind = .other
        }
        var gateway: String?
        for endpoint in path.gateways {
            if case .hostPort(let host, _) = endpoint {
                switch host {
                case .ipv4(let address): gateway = "\(address)"
                case .ipv6(let address): gateway = "\(address)"
                default: break
                }
                if gateway != nil { break }
            }
        }
        return ObservedPath(satisfied: usable, interfaceName: used?.name, interfaceKind: kind, gateway: gateway)
    }
}

/// CoreWLAN. Since macOS 14 a process needs Location Services permission to read the name; without it this returns nil
/// ("where available"). Not exercised by the tests.
public struct CoreWLANNames: WiFiNetworkNaming {
    public init() {}
    public func ssid(forInterface name: String?) -> String? {
        let client = CWWiFiClient.shared()
        if let name, let interface = client.interface(withName: name) { return interface.ssid() }
        return client.interface()?.ssid()
    }
}

/// What acts on a network change: the configuration service. A test puts one here that fails when told to.
public protocol NetworkChangeHandling: Sendable {
    @discardableResult
    func networkChanged(_ snapshot: NetworkSnapshot) async throws -> NetworkStatus
}
extension ConfigurationService: NetworkChangeHandling {}

/// Turns path reports into `NetworkSnapshot`s, drops repeats, and hands each change to `ConfigurationService.networkChanged`,
/// which uses `Configuration.automaticProfile(for:)` to pick the profile, saves the result and announces it.
///
/// A change that fails is tried again until it succeeds: otherwise the profile of the last network would stay on in this one. The wait doubles
/// from one second up to `HostPolicy.networkRetryLimit`. A newer network takes its place, and nothing waits while nothing failed.
///
/// macOS learns which device the router is a moment after joining, and can still hold the last network's until then. So the discovery reports
/// a network at once and looks a few times more in the first seconds (`HostPolicy.routerLooks`). After that it looks only when macOS reports
/// something. Each look that finds something else is a change like any other.
///
/// A VPN that connects, goes or is renamed is a change too. It never makes the network itself known: an entry that names a router or a Wi-Fi
/// network still needs exactly that one.
public actor NetworkDiscovery {
    /// What the one ordered stream carries: the source's reports, and the discovery's own reminders to itself.
    private enum Event: Sendable {
        case path(ObservedPath)
        case services(NetworkServices)
        case retry
        /// `last`: no further look follows by itself.
        case routerLook(last: Bool)
    }
    private let source: any NetworkPathSource
    private let wifi: any WiFiNetworkNaming
    private let routers: any RouterIdentifying
    private let serviceSource: any NetworkServiceSource
    private let target: any NetworkChangeHandling
    private let clock: any WallClock
    private var running = false
    /// The default route as the source reported it last, and what macOS says about its services.
    private var path: ObservedPath?
    private var services = NetworkServices()
    /// The network this Mac is in (`visibleNetwork`), whose router is looked for.
    private var network: ObservedPath?
    private var router: String?
    private var routerLooks: Task<Void, Never>?
    private var isLooking = false
    /// The first looks in this network have run their course. A report that repeats it looks again without calling it unsettled.
    private var hasSettled = false
    /// The last change that took effect. nil until one did, and after a failure, which may have taken effect in part: whatever network
    /// comes next, also the one before, is then handed over.
    private var applied: NetworkSnapshot?
    /// The change that failed last, and how often in a row.
    private var failed: (snapshot: NetworkSnapshot, times: Int)?
    private var retry: Task<Void, Never>?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// Events go through one ordered stream; a Task per report could reorder them.
    private var inbox: AsyncStream<Event>.Continuation?
    private var consumer: Task<Void, Never>?
    /// Events accepted from any thread and events fully handled, so `idle()` also waits for those that have not reached the actor yet.
    private let accepted = ReportCounter()
    private var delivered = 0
    /// Snapshots the configuration service took over so far (repeats are not counted).
    public private(set) var reported = 0

    public init(
        source: any NetworkPathSource, wifi: any WiFiNetworkNaming, routers: any RouterIdentifying, services: any NetworkServiceSource,
        target: any NetworkChangeHandling, clock: any WallClock
    ) {
        self.source = source
        self.wifi = wifi
        self.routers = routers
        serviceSource = services
        self.target = target
        self.clock = clock
    }

    public var isRunning: Bool { running }
    public func start() {
        guard !running else { return }
        running = true
        let (stream, continuation) = AsyncStream<Event>.makeStream()
        inbox = continuation
        consumer = Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.consume(event)
            }
        }
        // The services come first, so that the first network is reported with its VPNs.
        serviceSource.start { [accepted] services in
            accepted.increment()
            continuation.yield(.services(services))
        }
        source.start { [accepted] path in
            accepted.increment()
            continuation.yield(.path(path))
        }
    }
    public func stop() async {
        running = false
        source.cancel()
        serviceSource.cancel()
        inbox?.finish()
        inbox = nil
        await consumer?.value
        consumer = nil
        cancelRetry()
        stopLooking()
        path = nil
        network = nil
        router = nil
        hasSettled = false
        applied = nil
        let backlog = accepted.value
        delivered = max(delivered, backlog)
        resumeIdleWaiters()
    }

    private func consume(_ event: Event) async {
        if running {
            switch event {
            case .path(let seen):
                path = seen
                enter(visibleNetwork)
            case .services(let current):
                services = current
                // macOS changes its services also when it has checked the network's router.
                if visibleNetwork == network { look() } else { enter(visibleNetwork) }
            case .routerLook(let last):
                look()
                if last {
                    stopLooking()
                    hasSettled = true
                }
            case .retry: break
            }
            await apply()
        }
        delivered += 1
        resumeIdleWaiters()
    }

    /// A VPN that takes the default route hides the network it runs over, which is still the one this Mac joined.
    private var visibleNetwork: ObservedPath? {
        guard let path, path.satisfied, NetworkServices.isTunnel(path.interfaceName) else { return path }
        return services.uplink ?? path
    }
    /// Takes over what the source reported and starts looking for the router. In a network that is left, its router is forgotten.
    private func enter(_ seen: ObservedPath?) {
        if seen != network { (router, hasSettled) = (nil, false) }
        network = seen
        stopLooking()
        guard let seen, seen.satisfied, seen.gateway != nil else { return }
        look()
        isLooking = true
        routerLooks = Task { [clock, accepted, inbox] in
            for (number, wait) in HostPolicy.routerLooks.enumerated() {
                guard (try? await clock.sleep(for: wait)) != nil, !Task.isCancelled else { return }
                accepted.increment()
                inbox?.yield(.routerLook(last: number == HostPolicy.routerLooks.count - 1))
            }
        }
    }
    private func stopLooking() {
        routerLooks?.cancel()
        routerLooks = nil
        isLooking = false
    }
    /// An entry the kernel dropped because nothing was sent for a while says nothing new about a network this Mac did not leave.
    private func look() {
        guard let network, network.satisfied, let gateway = network.gateway else { return }
        if let found = routers.hardwareAddress(ofRouter: gateway, onInterface: network.interfaceName) { router = found }
    }

    /// Hands the network over, unless it is the one that is in force: the monitor repeats itself on many unrelated changes.
    private func apply() async {
        guard let snapshot = snapshot() else { return }
        if let applied, Self.isSameNetwork(applied, snapshot) { return cancelRetry() }
        do {
            try await target.networkChanged(snapshot)
            applied = snapshot
            reported += 1
            cancelRetry()
            Log.info(.config, "Network change reported (\(snapshot.satisfied ? "online" : "offline"))")
        } catch {
            applied = nil
            tryLater(snapshot)
        }
    }
    private func snapshot() -> NetworkSnapshot? {
        guard let network else { return nil }
        return NetworkSnapshot(
            satisfied: network.satisfied, interfaceName: network.interfaceName,
            interfaceKind: network.interfaceKind.map { NetworkInterfaceKind(rawValue: $0.rawValue) }, gateway: network.gateway,
            routerHardwareAddress: router, isSettling: isLooking && !hasSettled && router == nil ? true : nil,
            ssid: network.satisfied && network.interfaceKind == .wifi ? wifi.ssid(forInterface: network.interfaceName) : nil,
            vpnRemoteHostname: services.vpns.first.flatMap { $0.server ?? $0.name }, vpns: services.vpns.isEmpty ? nil : services.vpns, observedAt: clock.now())
    }

    private func tryLater(_ snapshot: NetworkSnapshot) {
        let times = failed.map { Self.isSameNetwork($0.snapshot, snapshot) ? $0.times + 1 : 1 } ?? 1
        // Said once for each network: a fault that lasts would repeat it for hours.
        if times == 1 { Log.error(.config, "Network change could not be applied and is tried again") }
        cancelRetry()
        failed = (snapshot, times)
        retry = remind(of: .retry, after: min(pow(2, Double(times - 1)), HostPolicy.networkRetryLimit))
    }
    private func cancelRetry() {
        failed = nil
        retry?.cancel()
        retry = nil
    }
    /// Puts `event` on the stream after `delay`, behind whatever the source reported by then.
    private func remind(of event: Event, after delay: TimeInterval) -> Task<Void, Never>? {
        guard running, let inbox else { return nil }
        return Task { [clock, accepted] in
            // A cancelled sleep is a reminder nobody needs any more.
            guard (try? await clock.sleep(for: delay)) != nil, !Task.isCancelled else { return }
            accepted.increment()
            inbox.yield(event)
        }
    }

    /// Returns when every event received so far has been handled, including ones still queued in the stream. It does not wait for a reminder
    /// that is not due.
    public func idle() async {
        while running, delivered < accepted.value {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    private func resumeIdleWaiters() {
        guard !running || delivered >= accepted.value else { return }
        let ready = idleWaiters
        idleWaiters.removeAll()
        for waiter in ready { waiter.resume() }
    }

    /// Whether both say the same, whenever they were seen.
    private static func isSameNetwork(_ a: NetworkSnapshot, _ b: NetworkSnapshot) -> Bool {
        var a = a
        a.observedAt = b.observedAt
        return a == b
    }
}

/// Counts events from whatever thread they come from.
private final class ReportCounter: Sendable {
    private let count = Mutex(0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}
