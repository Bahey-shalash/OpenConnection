import Foundation
import PolicyCore

func sampleConfiguration() -> Configuration {
    var r1 = Rule(id: "r1", action: .deny)
    r1.destination = Destination(.domain, "ads.example.com")
    r1.userID = 501
    r1.groupID = "apple"
    var r2 = Rule(id: "r2", action: .allow)
    r2.destination = Destination(.domain, "example.com")
    r2.userID = 502
    var r3 = Rule(id: "r3", action: .allow)
    r3.destination = Destination(.domain, "apple.com")
    let policy = Policy(
        rules: [r1, r2, r3],
        groups: [RuleGroup(id: "blk", enabled: true, isBlocklist: true, name: "Ad Blocklist"), RuleGroup(id: "apple", enabled: false, name: "Apple Apps")])
    return Configuration(
        policy: policy,
        profiles: [Profile(id: "home", name: "Home", mode: .interactive, priority: 1), Profile(id: "cafe", name: "Cafe", mode: .silentDeny, priority: 2)])
}
