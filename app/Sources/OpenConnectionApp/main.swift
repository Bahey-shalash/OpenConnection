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
    var body: some Scene { OpenConnectionScenes(model: delegate.model) }

    #if canImport(DNSResolver)
        static let factory: (@MainActor (AppModel) -> any SystemExtensionActivating)? = { model in
            DeploymentActivator(
                controller: DeploymentController(clock: model.clock), dnsSettings: { model.store.settings.dns }, activeProfile: { model.store.activeProfileID },
                publishProxySettings: { json in
                    guard model.store.settings.dnsProxy != json else { return }
                    model.store.settings.dnsProxy = json
                    await model.store.pushSettingsNow()
                }, clock: model.clock)
        }
    #else
        static let factory: (@MainActor (AppModel) -> any SystemExtensionActivating)? = nil
    #endif
}

/// Owns the one model of the process (SwiftUI creates the delegate once) and starts its background work when the app has
/// launched, whether or not the main window or the menu bar item is shown.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    // The composition root: one clock and one file system for the whole process.
    let model = OpenConnectionScenes.makeModel(clock: SystemClock(), fileSystem: LiveFileSystem(), activatorFactory: OpenConnectionApp.factory)
    func applicationDidFinishLaunching(_ notification: Notification) { OpenConnectionScenes.launch(model) }
}
