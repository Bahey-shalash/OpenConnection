import XCTest
import PolicyCore
@testable import OpenConnectionKit

@MainActor final class SimulationTests: XCTestCase {
    func testAskFlowRaisesAlertAndAnswerCreatesRuleAndReevaluates() async throws {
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
        XCTAssertEqual(sim.entries.first?.decision.action, .ask)
        await until("the simulated alert is queued") { model.alerts.queue.current != nil }
        let request = try XCTUnwrap(model.alerts.queue.current)
        XCTAssertEqual(request.processName, "curl")
        XCTAssertEqual(request.bestName, "files.example.org")
        model.alerts.queue.choice.scope = .host
        model.alerts.queue.choice.lifetime = .untilQuit
        await model.alerts.submit(.allow)
        XCTAssertTrue(model.alerts.queue.pending.isEmpty)
        XCTAssertEqual(model.store.rules.count, 2)
        let saved = try XCTUnwrap(model.store.rules.last)
        XCTAssertEqual(saved.lifetime?.kind, .untilProcessExit)
        // The until-quit rule uses the simulated process instance, so it matches the same flow after refresh.
        XCTAssertNotEqual(
            sim.entries.first?.decision.action, .ask, "decision after answering is no longer Ask: \(String(describing: sim.entries.first?.decision))")
    }
    func testDomainRuleAndModeAffectSimulation() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        sim.hostname = "example.com"
        sim.selectedAction = .deny
        sim.addDomainRule()
        sim.simulate()
        XCTAssertEqual(sim.entries.first?.decision.action, .deny)
        XCTAssertEqual(model.store.metadata(for: model.store.rules[0].id).useCount, 1, "the evaluation is recorded as rule use")
        model.controls.operationMode = .silentAllow
        sim.hostname = "other.example.org"
        sim.simulate()
        XCTAssertEqual(sim.entries.first?.decision.action, .allow)
        XCTAssertEqual(sim.notice, "Evaluated 2 synthetic flows with 1 rules. No live filtering.")
    }
    func testSampleDataLoadsValidConfiguration() throws {
        let store = makeStore()
        try SampleData.load(into: store.repository)
        XCTAssertNoThrow(try store.configuration.validate())
        XCTAssertFalse(store.blocklists.isEmpty)
        XCTAssertFalse(RuleQuery.rules(in: store.repository, item: .unapproved).isEmpty)
        XCTAssertFalse(RuleQuery.rules(in: store.repository, item: .temporary).isEmpty)
    }
}
