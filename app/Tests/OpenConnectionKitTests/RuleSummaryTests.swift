import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The sentence that describes a rule.
struct RuleSummaryTests {
    private func rule(_ action: Action, _ direction: Direction?, _ destination: Destination? = nil, transport: Transport? = nil) -> Rule {
        var r = Rule(id: "r", action: action, destination: destination)
        r.direction = direction
        r.transport = transport
        return r
    }

    @Test("a rule is described in a sentence and the process by its name")
    func ruleIsDescribedInASentenceAndTheProcessByItsName() {
        var r = domainRule(.deny, "example.com")
        r.ports = [PortRange(443)]
        r.transport = .tcp
        r.direction = .outgoing
        #expect(RuleSummary.describe(r) == "Block TCP connections to example.com and everything under it on port 443")
        #expect(RuleSummary.processName(nil) == "Any app")
        #expect(RuleSummary.processName(IdentityPattern(path: "/usr/bin/ssh")) == "ssh")
        #expect(RuleSummary.processName(IdentityPattern(path: "/Applications/Safari.app")) == "Safari")
    }

    @Test("several ports, or a range of them, are called ports")
    func severalPortsAreCalledPorts() {
        var r = rule(.deny, nil)
        r.ports = [PortRange(80), PortRange(443)]
        #expect(RuleSummary.describe(r) == "Block all connections on ports 80, 443")
        r.ports = [PortRange(8000, 8100)]
        #expect(RuleSummary.describe(r) == "Block all connections on ports 8000-8100")
    }

    @Test(
        "a rule about any place says which direction it covers",
        arguments: [
            (nil, "Allow all connections"), (.outgoing, "Allow all outgoing connections"), (.incoming, "Allow all incoming connections")
        ] as [(Direction?, String)])
    func ruleAboutAnyPlaceSaysItsDirection(direction: Direction?, sentence: String) {
        #expect(RuleSummary.describe(rule(.allow, direction)) == sentence)
        #expect(RuleSummary.describe(rule(.allow, direction, Destination(.any))) == sentence)
    }

    @Test(
        "a rule about one place says whether connections go to it, come from it or both",
        arguments: [
            (nil, "Ask about connections to and from 10.0.0.1"), (.outgoing, "Ask about connections to 10.0.0.1"),
            (.incoming, "Ask about connections from 10.0.0.1")
        ] as [(Direction?, String)])
    func ruleAboutOnePlaceSaysItsDirection(direction: Direction?, sentence: String) {
        #expect(RuleSummary.describe(rule(.ask, direction, Destination(.ip, "10.0.0.1"))) == sentence)
    }

    @Test("the German sentence puts the verb last", .shippedCatalogue("de"))
    func germanSentencePutsTheVerbLast() {
        #expect(RuleSummary.describe(rule(.deny, .outgoing)) == "Alle ausgehenden Verbindungen blockieren")
        let local = rule(.allow, .outgoing, Destination(.localNetwork), transport: .tcp)
        #expect(RuleSummary.describe(local) == "TCP-Verbindungen zu Geräten im lokalen Netzwerk erlauben")
    }
}
