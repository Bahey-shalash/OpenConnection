import Observation
import PortsTestSupport
@testable import OpenConnectionKit
import Foundation
import Testing

/// A connection alert opens its window in front: a hidden app is brought forward, so the alert is seen.
@MainActor struct AlertWindowPresenterTests {
    @MainActor @Observable final class Source {
        var kind: AlertKind?
        var arrivals = 0
        var isMinimized = false
    }

    @Test("an alert already waiting at attach is brought forward")
    func alertAlreadyWaitingAtAttachIsBroughtForward() {
        var opened: [String] = []
        var forward = 0
        let presenter = AlertWindowPresenter(kind: { .connection }, bringForward: { forward += 1 })
        presenter.attach(open: { opened.append($0) }, dismiss: { _ in })
        #expect(opened == [AlertWindowPresenter.windowID])
        #expect(forward == 1, "opened, then brought forward")
        presenter.attach(open: { opened.append($0) }, dismiss: { _ in })
        #expect(forward == 1, "attaching again does not reopen the window")
    }

    @Test("a later alert is brought forward and no alert does nothing")
    func laterAlertIsBroughtForwardAndNoAlertDoesNothing() async {
        let source = Source()
        var opened = 0
        var forward = 0
        let presenter = AlertWindowPresenter(kind: { source.kind }, bringForward: { forward += 1 })
        presenter.attach(open: { _ in opened += 1 }, dismiss: { _ in })
        #expect(forward == 0)
        source.kind = .connection
        await until("the presenter brings the window forward") { forward == 1 }
        #expect(opened == 1)
        #expect(forward == 1)
    }

    @Test("a window the person closed opens again for a new question, and not while it is on screen", arguments: [false, true])
    func closedWindowOpensAgain(isOpen: Bool) async {
        let source = Source()
        source.kind = .connection
        var opened = 0
        let presenter = AlertWindowPresenter(kind: { source.kind }, arrivals: { source.arrivals }, isOpen: { isOpen }, bringForward: {})
        presenter.attach(open: { _ in opened += 1 }, dismiss: { _ in })
        source.arrivals += 1
        for _ in 0..<100 where opened < 2 { await Task.yield() }
        #expect(opened == (isOpen ? 1 : 2))
    }

    @Test("the small badge stays over the app that gets the keyboard back, and the question that comes back does not")
    func minimizedQuestionStaysInSight() async {
        let source = Source()
        source.kind = .connection
        var opened = 0
        var inSight: [Bool] = []
        let presenter = AlertWindowPresenter(
            kind: { source.kind }, isMinimized: { source.isMinimized }, bringForward: {}, keepInSight: { inSight.append($0) })
        presenter.attach(open: { _ in opened += 1 }, dismiss: { _ in })
        source.isMinimized = true
        await until("the badge is kept in sight") { inSight == [true] }
        source.isMinimized = false
        await until("the question is an ordinary window again") { inSight == [true, false] }
        #expect(opened == 1)
    }

    @Test("the window stays until the farewell is over, and stays on when another question comes meanwhile", arguments: [false, true])
    func windowStaysForTheFarewell(another: Bool) async {
        let source = Source()
        source.kind = .connection
        var dismissed = 0
        var over: CheckedContinuation<Void, Never>?
        let presenter = AlertWindowPresenter(
            kind: { source.kind }, farewell: { await withCheckedContinuation { over = $0 } }, bringForward: {})
        presenter.attach(open: { _ in }, dismiss: { _ in dismissed += 1 })
        source.kind = nil
        await until("the farewell begins") { over != nil }
        #expect(dismissed == 0)
        if another { source.kind = .connection }
        over?.resume()
        for _ in 0..<100 where dismissed == 0 { await Task.yield() }
        #expect(dismissed == (another ? 0 : 1))
    }

    @Test("a badge made while the last answer's line still shows stays in sight when that line goes")
    func aBadgeMadeDuringTheFarewellStaysInSight() async {
        let source = Source()
        source.kind = .connection
        var inSight: [Bool] = []
        var opened = 0
        var over: CheckedContinuation<Void, Never>?
        let presenter = AlertWindowPresenter(
            kind: { source.kind }, isMinimized: { source.isMinimized }, isOpen: { false }, farewell: { await withCheckedContinuation { over = $0 } },
            bringForward: {}, keepInSight: { inSight.append($0) })
        presenter.attach(open: { _ in opened += 1 }, dismiss: { _ in })
        source.kind = nil
        await until("the farewell begins") { over != nil }
        source.kind = .connection
        await until("the next question shows") { opened == 2 }
        source.isMinimized = true
        await until("the badge is kept in sight") { inSight.count == 2 }
        over?.resume()
        await until("the farewell is over") { inSight.count == 3 }
        #expect(inSight.last == true)
    }

    @Test("the farewell of an earlier answer does not close the window before the later one's is over")
    func earlierFarewellLeavesTheLaterOne() async {
        let source = Source()
        source.kind = .connection
        var opened = 0
        var dismissed = 0
        var farewells: [CheckedContinuation<Void, Never>] = []
        let presenter = AlertWindowPresenter(
            kind: { source.kind }, isOpen: { true }, farewell: { await withCheckedContinuation { farewells.append($0) } }, bringForward: {})
        presenter.attach(open: { _ in opened += 1 }, dismiss: { _ in dismissed += 1 })
        source.kind = nil
        await until("the first farewell begins") { farewells.count == 1 }
        source.kind = .connection
        await until("the next question shows") { opened == 2 }
        source.kind = nil
        await until("the second farewell begins") { farewells.count == 2 }
        guard farewells.count == 2 else { return }
        farewells[0].resume()
        for _ in 0..<100 where dismissed == 0 { await Task.yield() }
        #expect(dismissed == 0, "the line about the second answer is still shown")
        farewells[1].resume()
        await until("the window closes") { dismissed == 1 }
    }

    /// Two notifications covered the app's name and the address in the first live alert.
    @Test(
        "the window opens clear of the notifications in the top right corner",
        arguments: [
            CGRect(x: 0, y: 0, width: 1512, height: 944), CGRect(x: 0, y: 0, width: 1024, height: 740), CGRect(x: -1920, y: 200, width: 1920, height: 1050)
        ])
    func windowOpensClearOfTheNotificationsInTheTopRightCorner(area: CGRect) {
        let size = CGSize(width: 480, height: 450)
        let corner = AlertWindowPlacement.topLeft(ofWidth: size.width, on: area)
        let window = CGRect(x: corner.x, y: corner.y - size.height, width: size.width, height: size.height)
        #expect(area.contains(window))
        #expect(window.maxX <= area.maxX - AlertWindowPlacement.bannerWidth)
        #expect(area.maxY - window.maxY == AlertWindowPlacement.topMargin, "near the top")
        if area.width > 1300 { #expect(window.midX == area.midX) }
        #expect(AlertWindowPlacement.topLeft(ofWidth: 900, on: area).x + 450 == window.midX, "a window not fitted yet has the same middle")
    }

    @Test("on a very narrow screen the window stays on the screen")
    func onAVeryNarrowScreenTheWindowStaysOnTheScreen() {
        let corner = AlertWindowPlacement.topLeft(ofWidth: 480, on: CGRect(x: 100, y: 0, width: 640, height: 480))
        #expect(corner.x == 100 + AlertWindowPlacement.sideMargin)
    }

    @MainActor @Observable final class Headline { var text = "Starting up" }

    @Test("a change is said once, and what was so at the start is not")
    func changeIsSaidOnce() async {
        let source = Headline()
        var said: [String] = []
        let news = SpokenNews(news: { [SpokenNews.Item(key: source.text, text: source.text)] }, say: { said.append($0) })
        news.start()
        news.start()
        source.text = "Your Mac is protected"
        await until("the first change is said") { said.count == 1 }
        source.text = "Protection is off"
        await until("the second change is said") { said.count == 2 }
        #expect(said == ["Your Mac is protected", "Protection is off"])
    }

    @Test("the question in front is news, and of its badge how many wait", .shippedCatalogue())
    func questionInFrontIsNews() async {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        #expect(graph.alerts.queue.spoken.text == nil)
        let request = sampleRequest()
        graph.alerts.enqueue(request)
        let shown = graph.alerts.queue.spoken
        #expect(shown.text == AlertRuleBuilder.summary(for: request))
        graph.alerts.enqueue(sampleRequest(host: "b.example.org"))
        #expect(graph.alerts.queue.spoken == shown, "one that waits behind it is not said yet")
        graph.alerts.queue.minimize()
        let badge = graph.alerts.spokenQuestion
        #expect(badge.text == "2 questions waiting")
        graph.alerts.enqueue(sampleRequest(host: "c.example.org"))
        #expect(graph.alerts.spokenQuestion.key != badge.key)
    }

    @Test("a message is said with a stop between its title and its text")
    func messageIsSaidInSentences() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.alerts.queue.post(GeneralAlert(title: "The filter stopped", message: "Connections pass."))
        #expect(graph.alerts.spokenQuestion.text == "The filter stopped. Connections pass.")
    }

    @Test("changes that come together are said in one breath, because each announcement cuts off the one before")
    func changesThatComeTogetherAreSaidInOneBreath() async {
        let source = Headline()
        var said: [String] = []
        let news = SpokenNews(
            news: { ["Blocked curl", "Is this right?", "Mail"].map { SpokenNews.Item(key: source.text, text: $0) } }, say: { said.append($0) })
        news.start()
        source.text = "changed"
        await until("the change is said") { !said.isEmpty }
        #expect(said == ["Blocked curl. Is this right? Mail"])
    }

    @Test("news waits until the press that brought it about has been read, and what comes meanwhile joins it")
    func newsWaitsForThePress() async {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 0))
        var said: [String] = []
        let announcer = Announcer(clock: clock) { said.append($0) }
        announcer.say("The rule was not saved")
        announcer.say("Try again")
        await clock.waitForSleepers()
        #expect(said.isEmpty)
        clock.advance(by: Announcer.pause)
        await until("the news is said") { !said.isEmpty }
        #expect(said == ["The rule was not saved. Try again"])
        announcer.say("Saved")
        await clock.waitForSleepers()
        clock.advance(by: Announcer.pause)
        await until("the next news is said") { said.count == 2 }
        #expect(said.last == "Saved")
    }

    @Test("a question that is answered by itself says so when it opens, and the seconds that pass are not news", .shippedCatalogue())
    func questionThatIsAnsweredByItselfSaysSo() async {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.alert.timeoutEnabled = true
        graph.store.settings.alert.timeoutSeconds = 20
        graph.store.settings.alert.timeoutAction = .deny
        let request = sampleRequest()
        graph.alerts.enqueue(request)
        let opened = graph.alerts.spokenQuestion
        #expect(opened.text == AlertRuleBuilder.summary(for: request) + ". Automatically blocked in 20 seconds")
        await graph.alerts.tick()
        #expect(graph.alerts.spokenQuestion.key == opened.key)
    }
}
