import Testing

@testable import DaemonHost

struct HostFeatureCatalogTests {
    /// The catalog lists the enabled features only, in the order the services start.
    @Test("the catalog lists the enabled features only")
    func catalogListsTheEnabledFeaturesOnly() {
        #expect(HostFeatureCatalog.enabled(HostFeatures()).count == 3)
        var off = HostFeatures()
        off.subscriptions = false
        #expect(HostFeatureCatalog.enabled(off).count == 2)
        off.networkDiscovery = false
        off.geo = false
        #expect(HostFeatureCatalog.enabled(off).count == 0)
    }
}
