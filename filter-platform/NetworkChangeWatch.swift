import Foundation
import PolicyWire
import SystemConfiguration

/// Tells the DNS proxy when macOS changes the network or its resolvers. The proxy also reads the resolvers for every new flow, but a program
/// keeps one flow for many queries, and the connections to an encrypted resolver outlive the network they were made on.
final class NetworkChangeWatch {
    private static let network = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
    private static let resolvers = ["State:/Network/Global/DNS"], scopedResolvers = ["State:/Network/Service/[^/]+/DNS"]
    private let store: SCDynamicStore

    /// The closure as an object, which the dynamic store retains for as long as it may call it.
    private final class Handler {
        let call: @Sendable (Bool) -> Void
        init(_ call: @escaping @Sendable (Bool) -> Void) { self.call = call }
    }

    /// Calls `onChange` on a queue of its own until the watch is released; true when open connections may lead nowhere now, false when only
    /// the resolvers changed. Nil when macOS refuses, which leaves the reading for every new flow.
    init?(onChange: @escaping @Sendable (_ network: Bool) -> Void) {
        let handler = Handler(onChange)
        var context = SCDynamicStoreContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Handler>.fromOpaque($0).retain().toOpaque()) },
            release: { Unmanaged<Handler>.fromOpaque($0).release() }, copyDescription: nil)
        let callback: SCDynamicStoreCallBack = { _, keys, info in
            guard let info else { return }
            Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().call(NetworkChangeWatch.isNetworkChange(keys as? [String] ?? []))
        }
        guard let store = SCDynamicStoreCreate(nil, "OpenConnection DNS proxy" as CFString, callback, &context),
            SCDynamicStoreSetNotificationKeys(store, (Self.network + Self.resolvers) as CFArray, Self.scopedResolvers as CFArray),
            SCDynamicStoreSetDispatchQueue(store, DispatchQueue(label: "local.openconnection.dns.network"))
        else {
            Log.error(.dns, "DNS proxy cannot watch the network", detail: String(cString: SCErrorString(SCError())))
            return nil
        }
        self.store = store
    }
    deinit { SCDynamicStoreSetDispatchQueue(store, nil) }

    static func isNetworkChange(_ keys: [String]) -> Bool { keys.contains(where: network.contains) }
}
