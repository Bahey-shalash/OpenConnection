import Clocks
import FileSystemPort
import SwiftUI
import OpenConnectionKit
#if canImport(DNSResolver)
    // Only the Xcode product (deployment/) compiles DeploymentController and DeploymentActivator and links the resolver.
    // The controller is created inside the closure, which runs when the user first asks to install or activate.
    import DNSResolver
#endif

@main struct OpenConnectionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene { OpenConnectionScenes(graph: delegate.graph) }

    #if canImport(DNSResolver)
        static let factory: (@MainActor (AppGraph) -> any SystemExtensionActivating)? = { graph in
            DeploymentActivator(
                controller: DeploymentController.live(clock: graph.clock), dnsSettings: { graph.store.settings.dns },
                activeProfile: { graph.store.activeProfileID },
                publishProxySettings: { json in
                    guard graph.store.settings.dnsProxy != json else { return }
                    graph.store.settings.dnsProxy = json
                    await graph.store.pushSettingsNow()
                }, clock: graph.clock)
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
    func applicationDidFinishLaunching(_ notification: Notification) { graph.launch() }
    func applicationWillTerminate(_ notification: Notification) { graph.lifecycle.willTerminate() }
}
