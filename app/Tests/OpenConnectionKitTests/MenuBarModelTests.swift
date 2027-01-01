import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// What a click on the octopus does: the shortest way when it is plain what is meant, the panel when it is not.
@MainActor struct MenuBarModelTests {
    private let connected = FilterVerificationStatus(
        enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: true, dnsProxyConnected: true)
    private func protected(clock: ManualClock = ManualClock()) async throws -> AppGraph {
        let backend = FakeBackend()
        await backend.setVerification(connected)
        let graph = AppGraph.testing(clock: clock)
        await graph.store.attach(backend)
        try #require(graph.controls.protection == .protected)
        return graph
    }
    private func click(_ graph: AppGraph) -> MenuBarModel.Answer {
        let answer = graph.menuBar.answer(to: .primary)
        graph.menuBar.carryOut(answer)
        return answer
    }

    @Test("a click turns protection off, the next one on again")
    func aClickTurnsProtectionOffAndOn() async throws {
        let graph = try await protected()
        #expect(graph.menuBar.look.status.face == Octopus.Pose(eyes: .awake))
        #expect(graph.menuBar.look.tip.contains("Click to turn protection off"))
        #expect(click(graph) == .turnOff)
        #expect(graph.controls.protection == .off && graph.menuBar.stillHolds(.turnOff))
        #expect(graph.menuBar.look.status.face == Octopus.Pose(eyes: .crossed, isUnlocked: true))
        #expect(graph.menuBar.look.tip.contains("Click to turn protection on"))
        graph.controls.pause(.hour)
        #expect(click(graph) == .turnOn)
        #expect(graph.controls.protection == .protected && graph.controls.resumesAt == nil)
    }

    @Test("a click ends Block Everything and leaves protection on")
    func aClickUnblocks() async throws {
        let graph = try await protected()
        graph.controls.blockAllTraffic = true
        #expect(graph.menuBar.look.status.face.eyes == .flat)
        #expect(click(graph) == .unblock)
        #expect(!graph.controls.blockAllTraffic && graph.controls.protection == .protected)
        #expect(graph.menuBar.stillHolds(.unblock), "so the callout with Block Again stays")
        graph.controls.blockAllTraffic = true
        #expect(!graph.menuBar.stillHolds(.unblock))
    }

    @Test("a waiting question is answered first, and protection stays on")
    func aWaitingQuestionComesFirst() async throws {
        let graph = try await protected()
        graph.alerts.enqueue(sampleRequest())
        #expect(graph.menuBar.look.status.face.eyes == .asking)
        #expect(click(graph) == .answerQuestion)
        #expect(graph.controls.filterEnabled)
        graph.controls.filterEnabled = false
        #expect(graph.menuBar.answer(to: .primary) == .turnOn, "with protection off that is what a click is for")
    }

    @Test("a click that could switch nothing opens the panel")
    func aClickThatCouldSwitchNothingOpensThePanel() async throws {
        let graph = try await protected()
        graph.store.mirror.suspendRemote()
        #expect(click(graph) == .openPanel)
        #expect(graph.controls.filterEnabled)
        #expect(!graph.menuBar.look.tip.contains("Click to"))
    }

    /// The command line tool can leave the switch off while everything is blocked, and the filter goes on blocking when the service leaves.
    @Test("a filter that holds everything blocked without the service is not shown as protection that is off")
    func aMacThatIsHeldClosedIsNotShownAsOff() async throws {
        let graph = try await protected()
        graph.controls.filterRuns = { true }
        graph.controls.blockAllTraffic = true
        graph.store.settings.general.filterEnabled = false
        graph.store.mirror.suspendRemote()
        #expect(graph.controls.isHeldClosed && graph.controls.showsBlocked, "the marks of the panel and the window go by this")
        #expect(graph.home.explanation == graph.controls.protectionDetail)
        #expect(graph.menuBar.look.status.face == Octopus.Pose(eyes: .flat))
        #expect(graph.menuBar.look.name.contains(tr("Everything Blocked")))
    }

    @Test("two fingers, the keyboard and a screen reader open the panel")
    func theOtherWaysOpenThePanel() async throws {
        let graph = try await protected()
        #expect(graph.menuBar.answer(to: .secondary) == .openPanel)
        #expect(graph.menuBar.answer(to: .pressed) == .openPanel)
    }

    /// A press through the accessibility interface comes without an event: the app's last one is still the current one then.
    @Test("only a click that has just been made counts as one, and only once")
    func onlyAFreshClickCounts() {
        #expect(MenuBarModel.isClick(at: 100, now: 100.1, answered: nil))
        #expect(MenuBarModel.isClick(at: 100, now: 101.5, answered: 90))
        #expect(!MenuBarModel.isClick(at: 100, now: 100.1, answered: 100))
        #expect(!MenuBarModel.isClick(at: 100, now: 103, answered: nil))
    }

    @Test("without the easy click the panel is on a click and the menu on the other")
    func withoutTheEasyClick() async throws {
        let graph = try await protected()
        graph.store.settings.controlCenter.clickSwitchesProtection = false
        #expect(graph.menuBar.answer(to: .primary) == .openPanel)
        #expect(graph.menuBar.answer(to: .pressed) == .openPanel)
        #expect(graph.menuBar.answer(to: .secondary) == .openMenu)
        #expect(graph.menuBar.look.tip == graph.home.headline)
    }

    private func denial(_ id: String, at date: Date) throws -> TrafficConnectionRow {
        try FakeTraffic.row(
            id, process: "/usr/bin/curl", host: "b.example", domain: "b.example", outcome: .denied, lastSeen: Int64(date.timeIntervalSince1970))
    }

    /// With no window open the connections are read every half minute, so most denials are older than the look lasts when the app hears of them.
    @Test("a denial shows for ten seconds from when the app hears of it, and only once", arguments: [0, 12, 29])
    func aDenialShowsForTenSeconds(age: Int) async throws {
        let clock = ManualClock()
        let graph = try await protected(clock: clock)
        // The settings are saved a moment after they came. Only the look is to be timed below.
        await clock.waitForSleepers()
        clock.advance(by: 1)
        let traffic = FakeTraffic()
        traffic.rows = [try denial("1", at: clock.now().addingTimeInterval(-TimeInterval(age)))]
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh(background: true)
        #expect(graph.menuBar.look.status.face.eyes == .squinting)
        graph.menuBar.followDenials()
        await clock.waitForNextWake(in: MenuBarStatus.flashSeconds)
        clock.advance(by: MenuBarStatus.flashSeconds - 0.1)
        #expect(graph.menuBar.look.status.face.eyes == .squinting)
        clock.advance(by: 0.1)
        await until("the face is calm") { graph.menuBar.look.status.face.eyes == .awake }
        await graph.monitor.refresh()
        #expect(graph.menuBar.look.status.face.eyes == .awake, "read again it is no news")
        traffic.rows.insert(try denial("2", at: clock.now()), at: 0)
        await graph.monitor.refresh()
        #expect(graph.menuBar.look.status.face.eyes == .squinting)
        graph.menuBar.followDenials()
        await clock.waitForNextWake(in: MenuBarStatus.flashSeconds)
        clock.advance(by: MenuBarStatus.flashSeconds)
        await until("the face is calm") { graph.menuBar.look.status.face.eyes == .awake }
        traffic.rows.removeFirst()
        await graph.monitor.refresh()
        #expect(graph.menuBar.look.status.face.eyes == .awake, "the one before is no news again when the last one was hidden")
    }

    /// The poll that reads the connections can come much later than half a minute after the one before it.
    @Test("a denial since the last reading is news however long ago that reading was")
    func aDenialSinceTheLastReadingIsNews() async throws {
        let clock = ManualClock()
        let graph = try await protected(clock: clock)
        let traffic = FakeTraffic()
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh(background: true)
        clock.advance(by: 60)
        traffic.rows = [try denial("1", at: clock.now().addingTimeInterval(-55))]
        await graph.monitor.refresh(background: true)
        #expect(graph.menuBar.look.status.face.eyes == .squinting)
    }

    @Test("a denial from before the app ran is no news")
    func anOldDenialIsNoNews() async throws {
        let clock = ManualClock()
        let graph = try await protected(clock: clock)
        let traffic = FakeTraffic()
        traffic.rows = [try denial("1", at: clock.now().addingTimeInterval(-60))]
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh()
        #expect(graph.monitor.recentlyDenied(now: clock.now()).count == 1)
        #expect(graph.menuBar.look.status.face.eyes == .awake)
    }

    @Test("the speed stands beside the octopus only when wanted, and is part of its name")
    func theSpeedIsAChoice() {
        let graph = AppGraph.testing()
        #expect(graph.menuBar.look.figures.isEmpty)
        for (contents, count) in [(MenuBarContents.total, 1), (.bothWays, 2), (.octopus, 0)] {
            graph.store.settings.controlCenter.contents = contents
            #expect(graph.store.settings.controlCenter.contents == contents)
            #expect(graph.menuBar.look.figures.count == count)
            #expect(graph.menuBar.look.name.contains("/s") == (count > 0))
        }
    }

    @Test("the speed stands there only while it is measured")
    func aSpeedNobodyMeasuresIsNotShown() async throws {
        let clock = ManualClock()
        let graph = try await protected(clock: clock)
        graph.store.settings.controlCenter.contents = .total
        #expect(graph.menuBar.look.figures == ["–/s"], "nothing was read yet")
        let traffic = FakeTraffic()
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh(background: true)
        let measured = graph.menuBar.look.figures
        #expect(measured != ["–/s"])
        traffic.seriesFailure = StoreError.invalid("damaged")
        await graph.monitor.refresh(background: true)
        #expect(graph.menuBar.look.figures == ["–/s"], "the last speed is not the one of now")
        traffic.seriesFailure = nil
        await graph.monitor.refresh(background: true)
        #expect(graph.menuBar.look.figures == measured)
        graph.controls.serviceLeft()
        graph.store.mirror.suspendRemote()
        #expect(graph.menuBar.look.figures == measured, "a restart of the service takes a second")
        await clock.waitForSleepers()
        clock.advance(by: QuickControls.returnTime)
        await until("the loss is said") { graph.controls.protection == .noService }
        #expect(graph.menuBar.look.figures == ["–/s"])
    }

    @Test("dragging the octopus out of the menu bar is the same as the setting")
    func draggingItOutIsTheSetting() {
        let graph = AppGraph.testing()
        #expect(graph.menuBar.isShown)
        graph.menuBar.wasRemoved()
        #expect(!graph.store.settings.general.showMenuBarExtra && !graph.menuBar.isShown)
    }

    @Test("the window under the item keeps to its left edge and to the screen")
    func theWindowKeepsToTheItemAndTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1_000, height: 800)
        let size = CGSize(width: 340, height: 500)
        #expect(
            MenuBarWindow.frame(for: size, under: CGRect(x: 400, y: 800, width: 30, height: 24), on: screen) == CGRect(x: 400, y: 296, width: 340, height: 500))
        #expect(MenuBarWindow.frame(for: size, under: CGRect(x: 900, y: 800, width: 30, height: 24), on: screen).maxX == 992)
    }

    @Test("content that is taller than its window yet hangs from the top, and is not cut off there")
    func contentHangsFromTheTop() {
        let content = NSView()
        content.heightAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        let holder = MenuBarWindow.hanging(content)
        for height in [200.0, 400] {
            holder.frame = CGRect(x: 0, y: 0, width: 340, height: height)
            holder.layoutSubtreeIfNeeded()
            #expect(content.frame.maxY == height && content.frame.height == max(300, height) && content.frame.width == 340)
        }
    }

    @Test("the shortcut opens the panel under the item, and a window without the item")
    func theShortcutOpensThePanelUnderTheItem() {
        let navigator = AppGraph.testing().navigator
        var windows: [String] = []
        var isThere = true
        var toggled = 0
        navigator.windowOpener = { windows.append($0) }
        navigator.panelOpener = {
            toggled += isThere ? 1 : 0
            return isThere
        }
        navigator.open(.controlCenter)
        #expect(windows.isEmpty && toggled == 1)
        isThere = false
        navigator.open(.controlCenter)
        #expect(windows == ["controlcenter"] && toggled == 1)
    }

    @Test("a new denial shows although the clock was set back after the one before")
    func aNewDenialShowsAfterTheClockWasSetBack() async throws {
        let clock = ManualClock()
        let graph = try await protected(clock: clock)
        let traffic = FakeTraffic()
        func deny(_ id: String) async throws {
            let time = Int64(clock.now().timeIntervalSince1970)
            traffic.rows.append(try FakeTraffic.row(id, process: "/usr/bin/curl", host: "b.example", domain: "b.example", outcome: .denied, lastSeen: time))
            await graph.monitor.refresh()
        }
        graph.monitor.feed.trafficSource = traffic
        try await deny("1")
        #expect(graph.menuBar.look.status.face.eyes == .squinting)
        clock.setWallClock(to: clock.now().addingTimeInterval(-3_600))
        #expect(graph.menuBar.look.status.face.eyes == .awake, "one from later than now is no news")
        try await deny("2")
        #expect(graph.menuBar.look.status.face.eyes == .squinting)
    }

    @Test("a click that ends Block Everything with the switch off says that protection is off")
    func aClickThatEndsTheBlockWithTheSwitchOff() async throws {
        let graph = try await protected()
        graph.store.settings.general.blockAllTraffic = true
        graph.store.settings.general.filterEnabled = false
        #expect(click(graph) == .turnOff)
        #expect(!graph.controls.blockAllTraffic && graph.menuBar.stillHolds(.turnOff), "so its callout with Turn On stays")
    }

    @Test("one question about the filter without an answer is no alarm, two are")
    func oneLostAnswerIsNoAlarm() async throws {
        let graph = try await protected()
        graph.store.mirror.status.take(verification: nil)
        #expect(graph.controls.protection == .protected && !graph.menuBar.look.status.isWarning)
        graph.controls.serviceLeft()
        #expect(graph.controls.isReturning, "the call was lost because the service restarts, which has its moment")
        let other = try await protected()
        for _ in 0..<2 { other.store.mirror.status.take(verification: nil) }
        #expect(other.controls.protection != .protected && other.menuBar.look.status.isWarning)
    }

    @Test("figures that change during a blink are there when it is over")
    func figuresThatChangeDuringABlinkStay() async {
        var drawn: [[String]] = []
        let face = MenuBarFace { _, look in drawn.append(look.figures) }
        func look(_ protection: ProtectionState, _ figures: String) -> MenuBarModel.Look {
            let status = MenuBarStatus(
                protection: protection, inactivityWarning: true, hasPendingAlert: false, operationMode: .interactive, silentModeSymbol: true,
                flashOnBlocked: true, justBlocked: false, everythingBlocked: false)
            return MenuBarModel.Look(status: status, figures: [figures])
        }
        face.show(look(.protected, "1 KB/s"))
        face.show(look(.off, "1 KB/s"))
        face.show(look(.off, "–/s"))
        await face.blinking?.value
        #expect(drawn.last == ["–/s"])
    }
}
