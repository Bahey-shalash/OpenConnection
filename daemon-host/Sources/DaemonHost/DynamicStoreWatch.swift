import Foundation
import PolicyWire
import SystemConfiguration

/// Calls back when macOS changes a value of its dynamic store, until it is released.
final class DynamicStoreWatch {
    private let store: SCDynamicStore

    /// The closure as an object, which the dynamic store retains for as long as it may call it.
    private final class Handler {
        let call: @Sendable () -> Void
        init(_ call: @escaping @Sendable () -> Void) { self.call = call }
    }

    /// nil when macOS refuses, which leaves the caller with what it reads itself.
    /// - Parameter patterns: regular expressions for the keys to watch.
    /// - Parameter failure: what the log says then.
    init?(patterns: [String], queue: DispatchQueue, failure: String, onChange: @escaping @Sendable () -> Void) {
        let handler = Handler(onChange)
        var context = SCDynamicStoreContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Handler>.fromOpaque($0).retain().toOpaque()) },
            release: { Unmanaged<Handler>.fromOpaque($0).release() }, copyDescription: nil)
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().call()
        }
        guard let store = SCDynamicStoreCreate(nil, "OpenConnection service" as CFString, callback, &context),
            SCDynamicStoreSetNotificationKeys(store, nil, patterns as CFArray), SCDynamicStoreSetDispatchQueue(store, queue)
        else {
            Log.error(.config, failure, detail: String(cString: SCErrorString(SCError())))
            return nil
        }
        self.store = store
    }
    deinit { SCDynamicStoreSetDispatchQueue(store, nil) }
}
