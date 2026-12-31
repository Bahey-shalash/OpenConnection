import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import DaemonHost

/// A step back after crashes must never open what the person closed.
struct StepBackTests {
    private func configuration(_ mode: OperationMode?, profiles: [String: OperationMode] = [:]) -> Configuration {
        var policy = Policy(rules: [])
        policy.mode = mode
        return Configuration(policy: policy, profiles: profiles.map { Profile(id: $0.key, name: $0.key, mode: $0.value) })
    }
    private func settings(_ general: String) -> ServiceSettings { ServiceSettings(json: Data(#"{"settings":{"general":{\#(general)}}}"#.utf8)) }

    @Test("Block mode stays, in general and in every profile")
    func blockModeStays() {
        #expect(StepBack.opens(configuration(.silentDeny), configuration(.interactive)))
        #expect(StepBack.opens(configuration(.silentDeny), configuration(nil)))
        #expect(StepBack.opens(configuration(nil, profiles: ["cafe": .silentDeny]), configuration(nil, profiles: ["cafe": .silentAllow])))
        #expect(StepBack.opens(configuration(nil, profiles: ["cafe": .silentDeny]), configuration(.silentDeny)), "the profile may be the active one")
        #expect(!StepBack.opens(configuration(.silentDeny), configuration(.silentDeny)))
        #expect(!StepBack.opens(configuration(.silentAllow), configuration(.silentDeny)))
        #expect(!StepBack.opens(configuration(nil, profiles: ["cafe": .silentAllow]), configuration(nil)))
    }

    @Test("Block Everything and the protection stay on")
    func blockEverythingStays() {
        #expect(StepBack.opens(settings(#""blockAllTraffic":true"#), settings(#""blockAllTraffic":false"#)))
        #expect(StepBack.opens(settings(#""filterEnabled":true"#), settings(#""filterEnabled":false"#)))
        #expect(!StepBack.opens(settings(#""blockAllTraffic":false"#), settings(#""blockAllTraffic":true"#)))
        #expect(!StepBack.opens(settings(#""filterFailMode":"allow""#), settings("")))
    }

    @Test("settings go back only when that changes what the service does")
    func sameSettingsStay() {
        #expect(StepBack.keeps(settings(#""showMenuBarExtra":false"#), over: settings("")))
        #expect(StepBack.keeps(settings(#""blockAllTraffic":true"#), over: settings("")))
        #expect(!StepBack.keeps(settings(#""allowApplePrograms":false"#), over: settings("")))
    }
}
