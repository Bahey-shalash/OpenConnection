import Foundation
import PolicyCore
import PolicyWire
import Synchronization
import SystemConfiguration

/// What macOS says about its network services beside the default route.
public struct NetworkServices: Sendable, Equatable {
    /// The connected VPNs, by name.
    public var vpns: [VPNConnection]
    /// The network under a VPN that takes the default route: the one Wi-Fi or cable service with a router. nil without one, and with several,
    /// because then nothing says which of them carries the VPN.
    public var uplink: ObservedPath?
    public init(vpns: [VPNConnection] = [], uplink: ObservedPath? = nil) {
        self.vpns = vpns
        self.uplink = uplink
    }
}

public protocol NetworkServiceSource: Sendable {
    /// Reports the services once before it returns, and again whenever macOS changes one, from any queue. The report may then be the same as
    /// before. Calling `start` again replaces the handler.
    func start(_ handler: @escaping @Sendable (NetworkServices) -> Void)
    func cancel()
}

/// Follows the network services in the dynamic store of macOS, which notifies about each change, so nothing polls.
///
/// A VPN set up in System Settings, and one of an app that registers there, is a service with a name (`Setup:/Network/Service/<id>`) and, while
/// it is connected, with addresses on a tunnel interface (`State:/Network/Service/<id>/IPv4`), often with the server beside them. A program
/// that only opens a tunnel interface of its own (`wg-quick`, `openvpn` in a terminal) registers no service and is not seen.
public final class SystemNetworkServices: NetworkServiceSource {
    private let watch = Mutex<ServiceWatch?>(nil)
    private let queue = DispatchQueue(label: "local.openconnection.network-services")
    public init() {}
    public func start(_ handler: @escaping @Sendable (NetworkServices) -> Void) {
        cancel()
        watch.withLock { $0 = ServiceWatch(queue: queue) { handler(NetworkServices(store: $0)) } }
        // On the queue of the notifications, so that this first report cannot overtake one of them.
        queue.sync { handler(NetworkServices(store: ServiceWatch.services())) }
    }
    public func cancel() { watch.withLock { $0 = nil } }
}

extension NetworkServices {
    /// `store` holds the dynamic store's values by their keys, as `ServiceWatch` selects them.
    init(store: [String: Any]) {
        let services = Set(store.keys.compactMap(Self.connectedService)).map { Service($0, in: store) }
        let uplinks = services.compactMap(\.uplink)
        self.init(
            vpns: services.compactMap(\.vpn).sorted { ($0.name ?? "", $0.server ?? "") < ($1.name ?? "", $1.server ?? "") },
            uplink: uplinks.count == 1 ? uplinks[0] : nil)
    }

    /// `State:/Network/Service/<id>/IPv4` or `IPv6`: the service has addresses, so it is connected.
    private static func connectedService(_ key: String) -> String? {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "State:", parts[1] == "Network", parts[2] == "Service", parts[4] == "IPv4" || parts[4] == "IPv6" else { return nil }
        return String(parts[3])
    }

    /// `ppp` counts too, although some modems use it: a path on it has no router to be known by either way.
    static func isTunnel(_ interface: String?) -> Bool { ["utun", "ipsec", "ppp"].contains { interface?.hasPrefix($0) ?? false } }
}

/// One connected network service with the values the dynamic store has about it.
private struct Service {
    private let setup, hardware, four, six: [String: Any]

    init(_ id: String, in store: [String: Any]) {
        func value(_ key: String) -> [String: Any] { store[key] as? [String: Any] ?? [:] }
        setup = value("Setup:/Network/Service/\(id)")
        hardware = value("Setup:/Network/Service/\(id)/Interface")
        (four, six) = (value("State:/Network/Service/\(id)/IPv4"), value("State:/Network/Service/\(id)/IPv6"))
    }
    private func text(_ key: CFString, in value: [String: Any]) -> String? {
        let text = (value[key as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == "" ? nil : text
    }
    private var interface: String? { text(kSCPropInterfaceName, in: four) ?? text(kSCPropInterfaceName, in: six) }

    var vpn: VPNConnection? {
        guard let interface, NetworkServices.isTunnel(interface) else { return nil }
        // Over `ppp` only L2TP is a VPN; the others are modems and DSL lines.
        if interface.hasPrefix("ppp"), text(kSCPropNetInterfaceSubType, in: hardware) != kSCValNetInterfaceSubTypeL2TP as String { return nil }
        let name = text(kSCPropUserDefinedName, in: setup)
        let server = text("ServerAddress" as CFString, in: four) ?? text("ServerAddress" as CFString, in: six)
        return name != nil || server != nil || carriesTraffic ? VPNConnection(name: name, server: server) : nil
    }
    /// macOS keeps several `utun` services of its own (for iCloud and nearby devices), without a name and with addresses that lead to no other
    /// network: link-local ones or, for a connected iPhone, unique local ones. Counting them would make "any VPN" true on every Mac.
    private var carriesTraffic: Bool {
        func addresses(_ service: [String: Any]) -> [NumericAddress] { (service["Addresses"] as? [String] ?? []).compactMap(NumericAddress.init) }
        return addresses(four).contains { $0.family == AF_INET && $0.bytes.prefix(2) != [169, 254] }
            || addresses(six).contains { $0.family == AF_INET6 && $0.bytes[0] & 0xe0 == 0x20 }
    }

    var uplink: ObservedPath? {
        guard let interface, !NetworkServices.isTunnel(interface), let router = text(kSCPropNetIPv4Router, in: four) else { return nil }
        let isWiFi = text(kSCPropNetInterfaceHardware, in: hardware) == kSCEntNetAirPort as String
        return ObservedPath(satisfied: true, interfaceName: interface, interfaceKind: isWiFi ? .wifi : .wired, gateway: router)
    }
}

/// Calls back when a network service gets or loses addresses or is renamed, until it is released.
private final class ServiceWatch {
    private static let addresses = ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Service/[^/]+/IPv6"], names = ["Setup:/Network/Service/[^/]+"]
    private let store: SCDynamicStore

    /// The closure as an object, which the dynamic store retains for as long as it may call it.
    private final class Handler {
        let call: @Sendable ([String: Any]) -> Void
        init(_ call: @escaping @Sendable ([String: Any]) -> Void) { self.call = call }
    }

    /// Nil when macOS refuses, which leaves the VPNs as they were at the start.
    init?(queue: DispatchQueue, onChange: @escaping @Sendable ([String: Any]) -> Void) {
        let handler = Handler(onChange)
        var context = SCDynamicStoreContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Handler>.fromOpaque($0).retain().toOpaque()) },
            release: { Unmanaged<Handler>.fromOpaque($0).release() }, copyDescription: nil)
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().call(ServiceWatch.services())
        }
        guard let store = SCDynamicStoreCreate(nil, "OpenConnection network services" as CFString, callback, &context),
            SCDynamicStoreSetNotificationKeys(store, nil, (Self.addresses + Self.names) as CFArray),
            SCDynamicStoreSetDispatchQueue(store, queue)
        else {
            Log.error(.config, "VPN connections cannot be followed", detail: String(cString: SCErrorString(SCError())))
            return nil
        }
        self.store = store
    }
    deinit { SCDynamicStoreSetDispatchQueue(store, nil) }

    /// Every network service as the store has it now, read in one go.
    static func services() -> [String: Any] {
        SCDynamicStoreCopyMultiple(nil, nil, (addresses + names + ["Setup:/Network/Service/[^/]+/Interface"]) as CFArray) as? [String: Any] ?? [:]
    }
}
