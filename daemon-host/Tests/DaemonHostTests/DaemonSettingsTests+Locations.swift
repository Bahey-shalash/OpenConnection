import Foundation
import Testing

@testable import DaemonHost

extension DaemonSettingsTests {
    @Test("the newer location keys validate and old files still load")
    func newerLocationKeysValidateAndOldFilesStillLoad() throws {
        let folder = try scratch.privateDirectory()
        let plain = try options(folder)
        #expect(throws: Never.self) { try plain.validate() }
        #expect(plain.resolvedStatePath == folder.path + "/configuration.enc.state")
        #expect(plain.generationCounterPath == nil)
        let outside = try options(folder, extra: { $0["generationCounterPath"] = "/private/tmp/oc-generation-outside" })
        #expect(throws: Never.self) { try outside.validate() }
        let inside = try options(folder, extra: { $0["generationCounterPath"] = folder.path + "/history.enc.traffic/traffic.generation" })
        #expect(throws: (any Error).self, "a counter inside the statistics directory is restored with it") { try inside.validate() }
        let relative = try options(folder, extra: { $0["generationCounterPath"] = "relative/path" })
        #expect(throws: (any Error).self) { try relative.validate() }
        let sameAsState = try options(folder, extra: { $0["statePath"] = folder.path + "/history.enc" })
        #expect(throws: (any Error).self) { try sameAsState.validate() }
        let keychain = try options(folder, extra: { $0["generationCounterKeychainAccount"] = "traffic-generation-v1" })
        #expect(throws: Never.self) { try keychain.validate() }
    }

    private func geoSettings(_ extra: [String: Any] = [:]) throws -> DaemonSettings {
        var object: [String: Any] = [
            "providerTeam": "A1B2C3D4E5", "providerBundleIdentifier": "local.openconnection.provider", "agentTeam": "A1B2C3D4E5",
            "agentBundleIdentifier": "local.openconnection.agent",
            "providerMachService": "local.openconnection.provider", "agentMachService": "local.openconnection.agent",
            "configurationPath": "/var/oc/configuration.enc",
            "historyPath": "/var/oc/history.enc", "keychainAccount": "master-v1", "keyIdentifier": "configuration-v1", "historySaveIntervalSeconds": 30
        ]
        for (key, value) in extra { object[key] = value }
        return try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test("the geolocation settings default, validate and keep their own paths")
    func geolocationSettingsDefaultValidateAndKeepTheirOwnPaths() throws {
        let plain = try geoSettings()
        #expect(plain.geoEnabled == nil)
        #expect(plain.resolvedGeoPath == "/var/oc/configuration.enc.geo")
        try plain.validate()
        let custom = try geoSettings([
            "geoPath": "/var/oc/geo", "geoSeedPath": "/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo", "geoEnabled": true,
            "geoUpdatesEnabled": false
        ])
        try custom.validate()
        #expect(custom.resolvedGeoPath == "/var/oc/geo")
        #expect(custom.geoUpdatesEnabled == false)
    }

    @Test(
        "a geolocation path that is relative or collides with another location is refused",
        arguments: [
            "geoPath=relative/geo", "geoPath=/var/oc/configuration.enc", "geoPath=/var/oc/history.enc", "geoPath=/var/oc/history.enc.traffic/geo",
            "geoPath=/var/oc/configuration.enc.subscriptions/geo", "geoSeedPath=seed.ocgeo"
        ])
    func geolocationPathThatIsRelativeOrCollidesWithAnotherLocationIsRefused(row: String) throws {
        let parts = row.split(separator: "=", maxSplits: 1).map(String.init)
        let settings = try geoSettings([parts[0]: parts[1]])
        #expect(throws: (any Error).self, "\(row)") { try settings.validate() }
    }

    @Test("the lifecycle service settings round trip with the geolocation ones")
    func lifecycleServiceSettingsRoundTripWithTheGeolocationOnes() throws {
        let settings = try geoSettings([
            "lifecycleMachService": "local.openconnection.policy.lifecycle", "lifecycleTeam": "A1B2C3D4E5",
            "lifecycleBundleIdentifier": "local.openconnection.endpointsecurity", "geoUpdatesEnabled": true
        ])
        try settings.validate()
        let again = try JSONDecoder().decode(DaemonSettings.self, from: try JSONEncoder().encode(settings))
        #expect(again.lifecycleMachService == "local.openconnection.policy.lifecycle")
        #expect(again.geoUpdatesEnabled == true)
    }
}
