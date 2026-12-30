import AgentClient
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// Late questions must not mislead: the answer counts for what the person saw, for the program they saw, and one program cannot push out the
/// questions of another.
extension AlertCoordinatorTests {
    private struct Rig {
        let alerts: AlertCoordinator
        let source: FakeSource
        let store: RuleStore
        let clock: ManualClock
    }
    private func question(_ host: String = "mail.example.com", app: String = "Mail", codeID: String? = nil, team: String? = nil) -> AlertRequest {
        let process = ProcessIdentity(
            path: "/Applications/\(app).app/Contents/MacOS/\(app)", codeIdentifier: codeID, teamIdentifier: team, instanceID: "one")
        let flow = Flow(
            id: UUID().uuidString, process: process, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.7", remotePort: 443,
            verifiedHostnames: [host], timestamp: .distantPast)
        return AlertRequest(
            prompt: Prompt(token: UUID(), flow: flow, principal: AgentPrincipal(userID: 501, sessionID: "s"), ruleID: nil, hideFromMonitor: false))
    }
    /// The app with a service that asks about everything no rule covers, and a question that has stood long enough to be clicked.
    private func rig(_ requests: [AlertRequest]) async throws -> Rig {
        let backend = FakeBackend()
        await backend.setPush(false)
        let clock = ManualClock()
        let store = makeStore(clock)
        await store.attach(backend)
        store.mode = .interactive
        let source = FakeSource(requests)
        let alerts = AlertCoordinator(clock: clock)
        alerts.context.source = source
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        alerts.context.stillAsked = { store.stillAsked($0) }
        await alerts.refresh()
        clock.advance(by: 1)
        await alerts.settle()
        return Rig(alerts: alerts, source: source, store: store, clock: clock)
    }

    @Test("a click meant for Once makes no lasting rule when macOS gave up just before it")
    func clickMeantForOnceMakesNoRule() async throws {
        let r = try await rig([question()])
        r.alerts.queue.choice.lifetime = .once
        await r.source.setRequests([])
        await r.alerts.refresh()
        let late = try #require(r.alerts.queue.current)
        #expect(r.alerts.isSettling, "the buttons mean something else now")
        await r.alerts.click(.allow, on: late, by: .person)
        #expect(r.store.rules.isEmpty)
        #expect(r.alerts.queue.choice.lifetime == .duration(7200))
        r.clock.advance(by: 0.5)
        await r.alerts.click(.allow, on: late, by: .person)
        #expect(r.store.rules.count == 1)
    }

    @Test("the second half of a double-click on Allow makes no rule when the first came too late")
    func secondHalfOfADoubleClickMakesNoRule() async throws {
        let r = try await rig([question()])
        r.alerts.queue.choice.lifetime = .once
        r.alerts.context.source = GoneSource()
        let request = try #require(r.alerts.queue.current)
        await r.alerts.click(.allow, on: request, by: .person)
        #expect(r.alerts.queue.current?.isLate == true)
        #expect(r.alerts.problem != nil)
        await r.alerts.click(.allow, on: request, by: .person)
        #expect(r.store.rules.isEmpty)
    }

    @Test("a program that tries again and again cannot keep the buttons from being clicked")
    func tryingAgainDoesNotHoldTheButtons() async throws {
        let r = try await rig([question()])
        r.alerts.queue.choice.lifetime = .forever
        for _ in 1...3 {
            await r.source.setRequests([])
            await r.alerts.refresh()
            #expect(!r.alerts.isSettling)
            await r.source.setRequests([question()])
            await r.alerts.refresh()
            #expect(!r.alerts.isSettling)
        }
        #expect(r.alerts.queue.pending.count == 1)
    }

    @Test("a program with another signature does not take over the question of the one before at the same place")
    func anotherSignatureIsAnotherQuestion() async throws {
        let r = try await rig([question(codeID: "com.example.mail", team: "ABCDE12345")])
        await r.source.setRequests([])
        await r.alerts.refresh()
        let late = try #require(r.alerts.queue.current)
        let other = question(codeID: "com.other.mail", team: "ZYXWV98765")
        await r.source.setRequests([other])
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.map(\.id) == [late.id, other.id])
        #expect(r.alerts.queue.current?.processTeam == "ABCDE12345")
    }

    @Test("a program with many questions pushes out its own late ones, never another program's or the one in front")
    func manyQuestionsPushOutTheirOwn() async throws {
        let r = try await rig([question("mail.example.com")])
        await r.source.setRequests([])
        await r.alerts.refresh()
        await r.source.setRequests([question("shop.example.com", app: "Shop")] + (1...30).map { question("site\($0).example.com", app: "Flood") })
        await r.alerts.refresh()
        await r.source.setRequests([])
        await r.alerts.refresh()
        let hosts = r.alerts.queue.pending.map(\.displayHost)
        #expect(hosts.count == AlertQueue.lateLimit)
        #expect(Array(hosts.prefix(2)) == ["mail.example.com", "shop.example.com"])
        #expect(hosts.last == "site30.example.com")
    }

    @Test("the question in front stays when its program has too many late ones")
    func theQuestionInFrontStays() async throws {
        let r = try await rig((1...30).map { question("site\($0).example.com") })
        let front = try #require(r.alerts.queue.current)
        await r.source.setRequests([])
        await r.alerts.refresh()
        #expect(r.alerts.queue.pending.count == AlertQueue.lateLimit)
        #expect(r.alerts.queue.current?.id == front.id)
        #expect(r.alerts.queue.pending.last?.displayHost == "site30.example.com")
    }
}

/// A service whose question ended before the answer arrived.
private struct GoneSource: PromptSource {
    func fetchRequests() async throws -> [AlertRequest] { [] }
    func respond(to request: AlertRequest, action: Action) async throws { throw AgentClientError.service(.stalePrompt) }
}
