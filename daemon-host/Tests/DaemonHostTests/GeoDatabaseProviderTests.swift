import FileSystemPort
import Foundation
import GeoLookup
import PortsTestSupport
import SharedTestSupport
import Testing
import PolicyWire

@testable import DaemonHost

struct GeoDatabaseProviderTests {
    private let scratch = ScratchFolder("daemon-geo-provider")

    @Test("the provider answers from the installed file and follows a reload")
    func providerAnswersFromTheInstalledFileAndFollowsAReload() throws {
        let folder = try scratch.privateDirectory()
        let store = try GeoDatabaseStore(directory: folder.appendingPathComponent("geo"), clock: ManualClock(), fileSystem: LiveFileSystem())
        let provider = GeoDatabaseProvider(store: store)
        #expect(!provider.hasDatabase)
        #expect(provider.location(forAddress: "198.51.100.5") == nil)
        #expect(provider.attribution == nil)
        #expect(!provider.reload(), "nothing installed yet")
        try GeoFixture.database(city: "Alpha").write(to: store.currentURL)
        #expect(provider.reload())
        let place = provider.location(forAddress: "198.51.100.5")
        #expect(
            place
                == TrafficLocation(
                    kind: .located, countryCode: "CH", continentCode: "EU", region: "Zurich", city: "Alpha", latitude: 47.3769, longitude: 8.5417))
        #expect(provider.location(forAddress: "192.0.2.1") == nil)
        #expect(provider.location(forAddress: "0.0.0.1") == nil)
        #expect(provider.location(forAddress: "2001:db8::5")?.city == "Frankfurt")
        #expect(provider.attribution == "IP Geolocation by DB-IP")
        #expect(provider.attributionURL == "https://db-ip.com")
        // a damaged replacement is not adopted
        try Data("broken".utf8).write(to: store.currentURL)
        #expect(!provider.reload())
        #expect(provider.location(forAddress: "198.51.100.5")?.city == "Alpha", "the loaded database stays in use")
    }
}
