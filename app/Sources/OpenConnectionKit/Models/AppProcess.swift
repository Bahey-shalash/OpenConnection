import AppKit

/// The process this app runs in, as `BackgroundRest` sees it: its memory, its person, and the copy of the app that takes its place.
@MainActor public protocol AppProcess: AnyObject {
    var identifier: Int32 { get }
    /// What macOS charges this process for, in bytes: the figure Activity Monitor shows as its memory.
    var footprint: UInt64 { get }
    /// Seconds since the person last touched the keyboard, the mouse or the trackpad.
    var secondsSinceInput: TimeInterval { get }
    /// A dialog that belongs to no window of ours waits for the person.
    var showsDialog: Bool { get }
    /// Lets closed windows take a last update, so that they drop what they no longer show, and gives unused memory back to macOS.
    func letGoOfMemory()
    func isRunning(_ process: Int32) -> Bool
    /// Starts another copy of this app behind everything else. Returns once macOS has started it.
    func startSuccessor(arguments: [String], environment: [String: String]) async throws -> any AppSuccessor
    func quit()
}
/// The copy that was started to take over.
@MainActor public protocol AppSuccessor {
    /// It is not needed after all.
    func dismiss()
}

@MainActor public final class LiveAppProcess: AppProcess {
    public init() {}
    public var identifier: Int32 { ProcessInfo.processInfo.processIdentifier }
    public var footprint: UInt64 {
        var usage = rusage_info_v4()
        let failed = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return failed == 0 ? usage.ri_phys_footprint : 0
    }
    public var secondsSinceInput: TimeInterval {
        // The event type that stands for any of them (`kCGAnyInputEventType`) has no name in Swift.
        CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0
    }
    public var showsDialog: Bool { NSApplication.shared.modalWindow != nil }
    public func letGoOfMemory() {
        for window in NSApplication.shared.windows where !window.isVisible && !window.isMiniaturized { window.layoutIfNeeded() }
        malloc_zone_pressure_relief(nil, 0)
    }
    public func isRunning(_ process: Int32) -> Bool { kill(process, 0) == 0 || errno == EPERM }
    public func startSuccessor(arguments: [String], environment: [String: String]) async throws -> any AppSuccessor {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.arguments = arguments
        configuration.environment = environment
        // Through macOS and not as a child process: the service judges a program by what started it, and a child would outlive its parent oddly.
        return RunningSuccessor(application: try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration))
    }
    public func quit() { NSApplication.shared.terminate(nil) }

    private struct RunningSuccessor: AppSuccessor {
        let application: NSRunningApplication
        func dismiss() { application.terminate() }
    }
}
