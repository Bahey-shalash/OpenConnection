import SwiftUI
import OpenConnectionKit
#if canImport(DNSResolver)
// Only the Xcode product (deployment/) compiles DeploymentController and DeploymentActivator and links the resolver.
// The controller is created inside the closure, which runs when the user first asks to install or activate.
import DNSResolver
#endif

@main struct OpenConnectionApp: App {
    var body: some Scene { OpenConnectionScenes(activatorFactory: Self.factory) }

    #if canImport(DNSResolver)
    static let factory: (@MainActor (AppModel) -> any SystemExtensionActivating)? = { model in
        DeploymentActivator(controller: DeploymentController(), dnsSettings: { model.store.settings.dns }, activeProfile: { model.store.activeProfileID },
                            publishProxySettings: { json in
                                guard model.store.settings.dnsProxy != json else { return }
                                model.store.settings.dnsProxy = json; await model.store.pushSettingsNow()
                            })
    }
    #else
    static let factory: (@MainActor (AppModel) -> any SystemExtensionActivating)? = nil
    #endif
}
