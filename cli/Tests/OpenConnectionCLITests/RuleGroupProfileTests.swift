import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionCLI

struct RuleGroupProfileTests {
    /// The group `apple` of the sample is switched off as a whole, so it applies in no profile.
    @Test("a group that is switched off is not said to apply in a profile", arguments: [["-e"], ["-d", "-e"]])
    func aDisabledGroupDoesNotApply(_ steps: [String]) async {
        let service = FakeService(configuration: sampleConfiguration())
        var last = ""
        for step in steps { last = await invoke(["rulegroup", "--profile", "Home", step, "Apple Apps"], service: service).out }
        #expect(last.contains("disabled as a whole"), "\(last)")
        let enabled = await invoke(["rulegroup", "--profile", "Home", "-e", "Ad Blocklist"], service: service).out
        #expect(!enabled.contains("disabled"), "\(enabled)")
    }
}
