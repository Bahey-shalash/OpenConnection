import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The simulation: a synthetic flow is evaluated against the rules, raises an alert when the answer is Ask, and is evaluated again when the rules change.
@MainActor struct SimulationTests {
    @Test("an Ask flow raises an alert and its answer makes a rule and evaluates the flow again")
    func askFlowRaisesAnAlertAndItsAnswerMakesARuleAndEvaluatesTheFlowAgain() async throws {
        let model = AppGraph.testing()
        try model.store.add(
            {
                var r = Rule(id: "ask", action: .ask)
                r.process = IdentityPattern(path: "/usr/bin/curl")
                return r
            }())
        let sim = model.simulation
        sim.processPath = "/usr/bin/curl"
        sim.hostname = "files.example.org"
        sim.simulate()
        #expect(sim.entries.first?.decision.action == .ask)
        await until("the simulated alert is queued") { model.alerts.queue.current != nil }
        let request = try #require(model.alerts.queue.current)
        #expect(request.processName == "curl")
        #expect(request.bestName == "files.example.org")
        model.alerts.queue.choice.scope = .host
        model.alerts.queue.choice.lifetime = .untilQuit
        await model.alerts.submit(.allow)
        #expect(model.alerts.queue.pending.isEmpty)
        #expect(model.store.rules.count == 2)
        let saved = try #require(model.store.rules.last)
        #expect(saved.lifetime?.kind == .untilProcessExit)
        // The until-quit rule uses the simulated process instance, so it matches the same flow after refresh.
        #expect(
            sim.entries.first?.decision.action != .ask, "decision after answering is no longer Ask: \(String(describing: sim.entries.first?.decision))")
    }

    @Test("a domain rule and the mode change the answer of the simulation")
    func domainRuleAndTheModeChangeTheAnswerOfTheSimulation() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        sim.hostname = "example.com"
        sim.selectedAction = .deny
        sim.addDomainRule()
        sim.simulate()
        #expect(sim.entries.first?.decision.action == .deny)
        #expect(model.store.metadata(for: model.store.rules[0].id).useCount == 1, "the evaluation is recorded as rule use")
        model.controls.operationMode = .silentAllow
        sim.hostname = "other.example.org"
        sim.simulate()
        #expect(sim.entries.first?.decision.action == .allow)
        #expect(sim.notice == "Tried 2 made-up connections. No real connection was touched.")
    }

    @Test("with nothing tried a change of the rules leaves the page empty, and taking the tries away empties it again")
    func withNothingTriedThePageIsEmpty() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        _ = try model.store.add(Rule(id: UUID().uuidString, action: .deny, destination: Destination(.domain, "example.com")))
        sim.refresh()
        #expect(sim.entries.isEmpty)
        #expect(sim.notice == "Tried nothing yet. No real connection is ever touched.")
        sim.simulate()
        #expect(sim.entries.count == 1)
        sim.flows = []
        sim.refresh()
        #expect(sim.entries.isEmpty)
    }
}
