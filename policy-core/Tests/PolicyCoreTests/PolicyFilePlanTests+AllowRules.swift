import Foundation
import Testing
@testable import PolicyCore

extension PolicyFilePlanTests {
    @Test("listed names that an allow rule covers are named with the rule")
    func namesAnAllowRuleCoversAreFound() throws {
        func rule(_ id: String, _ kind: DestinationKind, _ name: String, _ action: Action = .allow) -> Rule {
            Rule(id: id, action: action, destination: Destination(kind, name))
        }
        var off = rule("off", .domain, "ads.example")
        off.enabled = false
        var ended = rule("ended", .domain, "ads.example")
        ended.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1000))
        var several = rule("several", .domain, "")
        several.destination?.value = nil
        several.destination?.values = ["tracker.example", "x.tracker.example", "same.example"]
        let rules = [
            several,
            rule("child", .host, "ok.ads.example"), rule("above", .domain, "tracker.example"), rule("host-above", .host, "tracker.example"),
            rule("same", .domain, "same.example"), rule("deny", .domain, "ads.example", .deny), rule("other", .domain, "other.example"), off, ended,
            Rule(id: "any", action: .allow)
        ]
        let current = Configuration(policy: Policy(rules: rules))
        let source = PolicyFile.List(id: "ads", path: "ads.txt", format: .domains)
        let file = PolicyFile(mode: .enforce, profiles: [:], lists: [source], exceptions: [])
        let list = try PolicyFileList(source, data: Data("ads.example\nx.tracker.example\nsame.example\n".utf8))
        let found = try PolicyFilePlan(file, lists: [list], current: current).allowedNames(in: current, now: Date(timeIntervalSince1970: 2000))
        #expect(
            found.map { "\($0.name) \($0.ruleID)" } == [
                "ok.ads.example child", "same.example same", "same.example several", "x.tracker.example above", "x.tracker.example several"
            ])
    }
}
