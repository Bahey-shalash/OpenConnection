import Foundation
import GeoLookup
import HTTPTransport
import PolicyCore
import PolicyService
import PolicyWire
import SubscriptionUpdater
import TrafficStats

/// Automatic profile switching: reports each network change to the configuration service.
struct NetworkDiscoveryFeature: HostFeature {
    func isEnabled(_ features: HostFeatures) -> Bool { features.networkDiscovery }

    func register(into services: inout HostServices, context: HostBuildContext) async throws {
        let environment = context.environment
        services.register(
            NetworkDiscovery(
                source: environment.networkSource ?? SystemNetworkPathSource(), wifi: environment.wifiNames ?? CoreWLANNames(),
                routers: environment.routers ?? SystemRouterIdentity(), services: environment.networkServices ?? SystemNetworkServices(),
                target: context.core.configuration, clock: environment.clock))
    }
}

/// The online lists: their store, the updater, the scheduler that applies updates to the live policy, and the manager the agent calls.
struct SubscriptionsFeature: HostFeature {
    func isEnabled(_ features: HostFeatures) -> Bool { features.subscriptions }

    func register(into services: inout HostServices, context: HostBuildContext) async throws {
        let environment = context.environment
        let core = context.core
        let directory = URL(fileURLWithPath: context.settings.resolvedSubscriptionsPath)
        try environment.fileSystem.createDirectory(directory, mode: HostPolicy.storeDirectoryMode)
        let store = try SubscriptionStore(directory: directory, fileSystem: environment.fileSystem)
        do {
            if let copy = try store.unreadableCopy() { Log.error(.subscriptions, "The online list store could not be read and was set aside", detail: copy) }
        } catch { Log.error(.subscriptions, "The online list store could not be read", detail: "\(error)") }
        let updater = SubscriptionUpdater(
            store: store, fetcher: environment.fetcher ?? HTTPSFetcher(transport: environment.transport), clock: environment.clock,
            lsrulesParser: LSRulesParsers.policyCore, isPublicSuffix: { PublicSuffixList.bundled?.isPublicSuffix($0) ?? false })
        let scheduler = SubscriptionScheduler(updater: updater, store: store, configuration: core.configuration, clock: environment.clock)
        let changes = core.changes
        await scheduler.setChangeHandler { changes.publish(.subscriptions) }
        services.provide(updater)
        services.register(scheduler)
        services.provide(
            SubscriptionManager(updater: updater, store: store, scheduler: scheduler, configuration: core.configuration, changes: core.changes))
    }
}

/// Geolocation for the world map: a database the daemon owns, seeded from the one shipped with the app. It is updated from the DB-IP
/// download host only when `geoUpdatesEnabled` is set: by default nothing leaves the Mac.
struct GeoFeature: HostFeature {
    func isEnabled(_ features: HostFeatures) -> Bool { features.geo }

    func validateStorage(settings: DaemonSettings, boundary: LocalStorageBoundary) throws {
        try boundary.validateDirectory(URL(fileURLWithPath: settings.resolvedGeoPath))
    }

    func register(into services: inout HostServices, context: HostBuildContext) async throws {
        let environment = context.environment
        let settings = context.settings
        let store = try GeoDatabaseStore(
            directory: URL(fileURLWithPath: settings.resolvedGeoPath), seed: settings.geoSeedPath.map { URL(fileURLWithPath: $0) },
            clock: environment.clock, fileSystem: environment.fileSystem)
        let provider = GeoDatabaseProvider(store: store)
        services.provide(store)
        services.provide(provider)
        let traffic = context.core.traffic
        await traffic.setGeoProvider(provider.hasDatabase ? provider : nil)
        guard context.features.geoUpdates else { return }
        let updater = GeoDatabaseUpdater(
            store: store,
            downloader: environment.geoDownloader ?? HTTPGeoDownloader(transport: environment.transport, fileSystem: environment.fileSystem),
            clock: environment.clock, policy: environment.geoPolicy ?? GeoUpdatePolicy())
        let scheduler = GeoUpdateScheduler(
            updater: updater, provider: provider, clock: environment.clock, startDelay: environment.geoStartDelay ?? HostPolicy.geoStartDelay,
            checkInterval: environment.geoCheckInterval ?? HostPolicy.geoCheckInterval)
        await scheduler.setInstalledHandler { await traffic.setGeoProvider(provider) }
        services.register(scheduler)
    }
}

extension NetworkDiscovery: HostService {}
extension SubscriptionScheduler: HostService {}
extension GeoUpdateScheduler: HostService {}
extension ServiceTicker: HostService {}
