import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport

@testable import DaemonHost

/// Records every network change it is handed, and refuses as many as it is told to.
final class RecordingNetworkTarget: NetworkChangeHandling, @unchecked Sendable {
    struct Refused: Error {}
    private let lock = NSLock()
    private var seen: [NetworkSnapshot] = []
    private var refusals = 0
    private let signal = EventSignal()

    func refuse(_ count: Int) { lock.withLock { refusals = count } }
    /// Every change handed over, also the refused ones.
    var changes: [NetworkSnapshot] { lock.withLock { seen } }

    func networkChanged(_ snapshot: NetworkSnapshot) async throws -> NetworkStatus {
        let refused = lock.withLock { () -> Bool in
            seen.append(snapshot)
            defer { refusals = max(refusals - 1, 0) }
            return refusals > 0
        }
        signal.notify()
        if refused { throw Refused() }
        return NetworkStatus(snapshot: snapshot)
    }
    /// True once `count` changes were handed over, false after five seconds without.
    func waitFor(_ count: Int) async -> Bool { await signal.wait { [unowned self] in changes.count >= count } }
}

/// A started discovery with every source replaced.
struct DiscoveryBench {
    let source = FakePathSource()
    let target = RecordingNetworkTarget()
    let routers = FakeRouters()
    let services = FakeNetworkServices()
    let clock = ManualClock()
    let discovery: NetworkDiscovery

    init() {
        discovery = NetworkDiscovery(source: source, wifi: NoWiFiNames(), routers: routers, services: services, target: target, clock: clock)
    }
    /// Lets every further look at the router happen.
    func finishLooking() async {
        for wait in HostPolicy.routerLooks {
            await clock.waitForSleepers()
            let looks = routers.looks
            clock.advance(by: wait)
            await routers.waitFor(looks + 1)
            await discovery.idle()
        }
    }
    func report(_ path: ObservedPath) async {
        source.emit(path)
        await discovery.idle()
    }
    /// Moves the time on once the discovery waits for it, and returns when `count` changes were handed over in all.
    func pass(_ seconds: TimeInterval, until count: Int) async -> Bool {
        await clock.waitForSleepers()
        clock.advance(by: seconds)
        let reached = await target.waitFor(count)
        await discovery.idle()
        return reached
    }
}

extension ObservedPath {
    static func wifi(_ gateway: String?, on interface: String = "en0") -> ObservedPath {
        ObservedPath(satisfied: true, interfaceName: interface, interfaceKind: .wifi, gateway: gateway)
    }
    /// A network without a router.
    static func bare(_ interface: String) -> ObservedPath { ObservedPath(satisfied: true, interfaceName: interface, interfaceKind: .wired) }
    static let offline = ObservedPath(satisfied: false)
}
