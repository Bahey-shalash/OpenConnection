import Clocks
import Foundation
import ServiceManagement
import PolicyWire

// Pieces of the deployment flow that do not touch NetworkExtension, SystemExtensions or the shared managers, so the package checks can test them.
// DeploymentController and DeploymentActivator (compiled by the Xcode project only) use them.

/// Observable progress of one deployment step.
enum DeploymentStep: Equatable {
    case idle, requested, awaitingApproval, completed
    case failed(String)
    var isPending: Bool { self == .requested }

    /// The step of the policy daemon's registration for what macOS reports now, or nil when macOS reports it as not registered or not found.
    /// `register()` returns before the user approves the daemon in System Settings, so the step must come from the status, not from the call.
    static func daemon(_ status: SMAppService.Status) -> DeploymentStep? {
        switch status {
        case .enabled: return .completed
        case .requiresApproval: return .awaitingApproval
        case .notRegistered, .notFound: return nil
        @unknown default: return nil
        }
    }
}

/// The requests still in flight, and a way to wait until every one of them has ended (completed or failed).
/// Uninstall uses it to unregister the policy daemon only after the extensions have been told to stop and answered.
@MainActor final class PendingRequests<Key: Hashable> {
    private var pending: Set<Key> = []
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var timers: [UUID: Task<Void, Never>] = [:]
    private let clock: any WallClock

    init(clock: any WallClock) { self.clock = clock }

    var isEmpty: Bool { pending.isEmpty }
    func begin(_ key: Key) { pending.insert(key) }

    /// Records that `key` has completed or failed. Wakes every waiter once nothing is left.
    func end(_ key: Key) {
        pending.remove(key)
        guard pending.isEmpty else { return }
        for id in Array(waiters.keys) { resume(id, returning: true) }
    }

    /// True when no request is pending (now or later), false when `limit` seconds pass first. The pending requests stay recorded either way.
    func waitUntilEmpty(limit: TimeInterval) async -> Bool {
        if pending.isEmpty { return true }
        let id = UUID()
        return await withCheckedContinuation { continuation in
            waiters[id] = continuation
            timers[id] = Task { @MainActor [weak self, clock] in
                try? await clock.sleep(for: max(0, limit))
                guard !Task.isCancelled else { return }
                self?.resume(id, returning: false)
            }
        }
    }

    private func resume(_ id: UUID, returning value: Bool) {
        timers.removeValue(forKey: id)?.cancel()
        waiters.removeValue(forKey: id)?.resume(returning: value)
    }
}

/// Why the activator reports the Endpoint Security extension as unavailable.
enum EndpointSecurityAvailability {
    static let extensionPath = "Contents/Library/SystemExtensions/\(ServiceNames.endpointSecurityBundleIdentifier).systemextension"

    /// The extension cannot be activated in any build: macOS loads an Endpoint Security client only with Apple's
    /// `com.apple.developer.endpoint-security.client` entitlement, which Apple grants on request and this project does not hold.
    /// The text says which situation this build is in, and is true for both.
    static func reason(appBundle: URL) -> String {
        guard FileManager.default.fileExists(atPath: appBundle.appendingPathComponent(extensionPath).path) else {
            return "This build has no Endpoint Security extension."
        }
        return "Endpoint Security is not entitled: it needs Apple's com.apple.developer.endpoint-security.client entitlement, "
            + "which this project does not hold, so macOS will not load the extension in this build."
    }
}
