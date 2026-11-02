import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The updater of a build.
struct PackageUpdaterTests {
    @Test("an updater made for the built-in endpoint reports a configuration problem")
    func updaterMadeForTheBuiltInEndpointReportsAConfigurationProblem() {
        #expect(PackageUpdater.make(endpoint: .builtIn, clock: ManualClock(), fileSystem: InMemoryFileSystem()).configurationProblem != nil)
    }
}
