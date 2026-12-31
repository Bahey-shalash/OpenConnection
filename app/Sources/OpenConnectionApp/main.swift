import Clocks
import FileSystemPort
import SwiftUI
import OpenConnectionKit
#if canImport(DNSResolver)
    // Only the Xcode product (deployment/) compiles DeploymentController and DeploymentActivator and links the resolver.
    // The controller is created inside the closure, which runs when the user first asks to install or activate.
    import DNSResolver
#endif

/// The start of the process. A copy that was started to draw the map for Home does that and ends, before anything of the app is built.
@main enum Launch {
    static func main() {
        StillMapDrawer.drawIfAsked()
        OpenConnectionApp.main()
    }
}

struct OpenConnectionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene { OpenConnectionScenes(graph: delegate.graph) }

    #if canImport(DNSResolver)
        static let factory: (@MainActor (AppGraph) -> any SystemExtensionActivating)? = { graph in
            DeploymentActivator(
                controller: DeploymentController.live(clock: graph.clock), dnsSettings: { graph.store.settings.dns },
                activeProfile: { graph.store.activeProfileID },
                publishProxySettings: { json in
                    if graph.store.settings.dnsProxy != json { graph.store.settings.dnsProxy = json }
                    await graph.store.pushSettingsNow()
                }, publishedProxySettings: { graph.store.settings.dnsProxy },
                runningProxySettings: { graph.store.mirror.status.filterVerification?.dnsProxySettingsFingerprint }, clock: graph.clock)
        }
    #else
        static let factory: (@MainActor (AppGraph) -> any SystemExtensionActivating)? = nil
    #endif
}

/// Owns the one graph of the process (SwiftUI creates the delegate once) and starts its lifecycle when the app has launched, whether or
/// not the main window or the menu bar item is shown.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    // The composition root: one clock and one file system for the whole process.
    let graph = AppGraph.live(clock: SystemClock(), fileSystem: LiveFileSystem(), activatorFactory: OpenConnectionApp.factory)
    private let dock = DockPresence()
    override init() {
        super.init()
        FocusFilter.follower = graph.focus
        graph.focus.current = FocusFilter.now
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        // A copy that takes over from the one before it has no window. The earlier it leaves the Dock, the less there is to see.
        if graph.rest.predecessor != nil { NSApp.setActivationPolicy(.accessory) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // macOS reopens what ran when the Mac was restarted, and that start looks like the person's own. Only the login item opens the app at
        // login, so that the switch in Settings is what decides and the app comes back without a window.
        NSApp.disableRelaunchOnLogin()
        let atLogin = openedAtLogin
        let takesOver = graph.rest.predecessor != nil
        let withoutWindow = atLogin || takesOver
        dock.start(withoutWindow: withoutWindow)
        if withoutWindow { graph.rest.startedWithoutWindow() }
        dock.onChange = { [graph] in graph.rest.windowsChanged(open: $0) }
        dock.onSmallClose = { [graph] in graph.rest.smallWindowClosed() }
        if takesOver { Task { await graph.takeOver() } } else { graph.launch(atLogin: atLogin) }
    }
    /// Opening the app while it runs without a window (a click in the Dock, Finder or Spotlight) shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        graph.navigator.open(.main)
        return false
    }
    /// Whether macOS opened the app as a login item, which the event that opened it says.
    private var openedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
    func applicationWillTerminate(_ notification: Notification) { graph.lifecycle.willTerminate() }
}
