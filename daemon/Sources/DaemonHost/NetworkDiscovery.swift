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
public struct NoWiFiNames: WiFiNetworkNaming {
    public init() {}
    public func ssid(forInterface name: String?) -> String? { nil }
}

/// `NWPathMonitor`. The gateway and interface come from the monitor's current path: the first available interface that the
/// path says it uses, and the first IP gateway. VPN remote hostnames are not visible through this API (limitation).
public final class SystemNetworkPathSource: NetworkPathSource, @unchecked Sendable {
    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "local.openconnection.network-path")
    public init() {}
    public func start(_ handler: @escaping @Sendable (ObservedPath) -> Void) {
        cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in handler(Self.observed(path)) }
        lock.withLock { self.monitor = monitor }
        monitor.start(queue: queue)
    }
    public func cancel() {
        lock.withLock {
            monitor?.cancel()
            monitor = nil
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

/// Turns path reports into `NetworkSnapshot`s, drops repeats, and hands each change to `ConfigurationService.networkChanged`,
/// which uses `Configuration.automaticProfile(for:)` to pick the profile, saves the result and announces it.
public actor NetworkDiscovery {
    private let source: any NetworkPathSource
    private let wifi: any WiFiNetworkNaming
    private let configuration: ConfigurationService
    private let clock: any WallClock
    private var running = false
    private var last: NetworkSnapshot?
    private var pending: [ObservedPath] = []
    private var processing = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// Source reports go through one ordered stream; a Task per report could reorder them.
    private var inbox: AsyncStream<ObservedPath>.Continuation?
    private var consumer: Task<Void, Never>?
    /// Reports accepted from the source (counted on the source's thread) and reports fully handled, so `idle()` also
    /// waits for reports that have not reached the actor yet.
    private let accepted = ReportCounter()
    private var delivered = 0
    /// Snapshots handed to the configuration service so far (repeats are not counted).
    public private(set) var reported = 0
    public private(set) var failures = 0

    public init(
        source: any NetworkPathSource, wifi: any WiFiNetworkNaming, configuration: ConfigurationService, clock: any WallClock
    ) {
        self.source = source
        self.wifi = wifi
        self.configuration = configuration
        self.clock = clock
    }

    public var isRunning: Bool { running }
    public func start() {
        guard !running else { return }
        running = true
        let (stream, continuation) = AsyncStream<ObservedPath>.makeStream()
        inbox = continuation
        consumer = Task { [weak self] in
            for await path in stream {
                guard let self else { return }
                await self.consume(path)
            }
        }
        source.start { [accepted] path in
            accepted.increment()
            continuation.yield(path)
        }
    }
    public func stop() async {
        running = false
        source.cancel()
        inbox?.finish()
        inbox = nil
        await consumer?.value
        consumer = nil
        let backlog = accepted.value
        delivered = max(delivered, backlog)
        await idle()
    }

    private func consume(_ path: ObservedPath) async {
        await handle(path)
        delivered += 1
        resumeIdleWaiters()
    }

    /// One report from the source. Reports are processed in order, one at a time.
    public func handle(_ path: ObservedPath) async {
        guard running else { return }
        pending.append(path)
        if processing { return }
        processing = true
        while !pending.isEmpty, running {
            let next = pending.removeFirst()
            let snapshot = NetworkSnapshot(
                satisfied: next.satisfied, interfaceName: next.interfaceName,
                interfaceKind: next.interfaceKind.map { NetworkInterfaceKind(rawValue: $0.rawValue) }, gateway: next.gateway,
                ssid: next.satisfied && next.interfaceKind == .wifi ? wifi.ssid(forInterface: next.interfaceName) : nil, observedAt: clock.now())
            // Same network as the last report: nothing to do (the monitor repeats itself on many unrelated changes).
            if let last, Self.sameNetwork(last, snapshot) { continue }
            last = snapshot
            do {
                _ = try await configuration.networkChanged(snapshot)
                reported += 1
                Log.info(.config, "Network change reported (\(snapshot.satisfied ? "online" : "offline"))")
            } catch {
                failures += 1
                Log.error(.config, "Network change could not be applied")
            }
        }
        processing = false
        resumeIdleWaiters()
    }

    /// Returns when every report received so far has been handled, including ones still queued in the stream.
    public func idle() async {
        while processing || delivered < accepted.value {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    private func resumeIdleWaiters() {
        guard !processing, delivered >= accepted.value else { return }
        let ready = idleWaiters
        idleWaiters.removeAll()
        for waiter in ready { waiter.resume() }
    }

    private static func sameNetwork(_ a: NetworkSnapshot, _ b: NetworkSnapshot) -> Bool {
        a.satisfied == b.satisfied && a.interfaceName == b.interfaceName && a.interfaceKind == b.interfaceKind && a.gateway == b.gateway && a.ssid == b.ssid
            && a.vpnRemoteHostname == b.vpnRemoteHostname
    }
}

/// Counts source reports from whatever thread the source calls back on.
private final class ReportCounter: Sendable {
    private let count = Mutex(0)
    func increment() { count.withLock { $0 += 1 } }
    var value: Int { count.withLock { $0 } }
}
