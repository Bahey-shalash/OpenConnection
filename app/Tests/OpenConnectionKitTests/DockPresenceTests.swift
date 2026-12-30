import Testing

@testable import OpenConnectionKit

/// The app is in the Dock while one of its own windows is open, and only then.
@MainActor struct DockPresenceTests {
    /// The windows and the hidden state the app reports, and every change of the Dock.
    @MainActor private final class Screen {
        var windows: [DockPresence.WindowFacts] = []
        var isHidden = false
        var changes: [Bool] = []
        var isActive = true
        var timesFocused = 0
        lazy var dock = DockPresence(
            windows: { self.windows }, isHidden: { self.isHidden }, show: { self.changes.append($0) }, isActive: { self.isActive },
            focus: { self.timesFocused += 1 })
    }

    private func window(_ id: String?, visible: Bool = true, miniaturized: Bool = false, ordinary: Bool = true) -> DockPresence.WindowFacts {
        DockPresence.WindowFacts(identifier: id, isVisible: visible, isMiniaturized: miniaturized, isOrdinary: ordinary)
    }

    @Test("a start at login leaves the Dock, a window brings the app back, closing it takes the app out again")
    func theDockFollowsTheWindows() {
        let screen = Screen()
        screen.dock.start(withoutWindow: true)
        #expect(screen.changes == [false])
        screen.windows = [window("main-AppWindow-1")]
        screen.dock.update()
        screen.dock.update()
        #expect(screen.changes == [false, true], "an unchanged state asks macOS nothing")
        screen.windows = [window("main-AppWindow-1", visible: false)]
        screen.dock.update()
        #expect(screen.changes == [false, true, false])
    }

    @Test("a window opened from the menu bar panel gets the keyboard once the panel is gone and the app is in front")
    func aWindowOpenedFromThePanelGetsTheKeyboard() {
        let screen = Screen()
        screen.dock.start(withoutWindow: true)
        var panel = window(nil, ordinary: false)
        panel.isKey = true
        var main = window("main-AppWindow-1")
        screen.isActive = false
        screen.windows = [panel, main]
        screen.dock.update()
        #expect(screen.timesFocused == 0, "the panel still has it")
        screen.windows = [main]
        screen.dock.update()
        #expect(screen.timesFocused == 0, "the app is not in front yet")
        screen.isActive = true
        screen.dock.update()
        #expect(screen.timesFocused == 1)
        main.isKey = true
        screen.windows = [main]
        screen.dock.update()
        main.isKey = false
        screen.windows = [main]
        screen.dock.update()
        #expect(screen.timesFocused == 1, "from then on the person decides which window has it")
    }

    @Test("an app the person opened stays in the Dock until its window was there")
    func anAppThePersonOpenedKeepsItsPlace() {
        let screen = Screen()
        screen.dock.start(withoutWindow: false)
        #expect(screen.changes.isEmpty)
    }

    @Test("a window that is only minimized keeps the app in the Dock")
    func aMinimizedWindowKeepsTheApp() {
        let screen = Screen()
        screen.windows = [window("main-AppWindow-1", visible: false, miniaturized: true)]
        screen.dock.update()
        #expect(screen.changes.isEmpty)
    }

    @Test("a hidden app stays in the Dock, or nobody could bring it back")
    func aHiddenAppStaysInTheDock() {
        let screen = Screen()
        screen.windows = [window("main-AppWindow-1", visible: false)]
        screen.isHidden = true
        screen.dock.update()
        #expect(screen.changes.isEmpty)
    }

    @Test("a question, the panel and the menu bar item bring no Dock icon", arguments: ["alert-AppWindow-1", "controlcenter-AppWindow-1", nil])
    func whatComesByItselfBringsNoIcon(identifier: String?) {
        let screen = Screen()
        screen.dock.start(withoutWindow: true)
        screen.windows = [window(identifier, ordinary: identifier != nil)]
        screen.dock.update()
        #expect(screen.changes == [false])
    }

    @Test("it tells when the last window closed and when one opens again, and not at the start")
    func itTellsWhenTheLastWindowClosed() {
        let screen = Screen()
        var open: [Bool] = []
        screen.dock.start(withoutWindow: true)
        screen.dock.onChange = { open.append($0) }
        screen.windows = [window("main-AppWindow-1"), window("monitor-AppWindow-1")]
        screen.dock.update()
        screen.windows = [window("main-AppWindow-1", visible: false), window("monitor-AppWindow-1")]
        screen.dock.update()
        #expect(open == [true], "one window is still open")
        screen.windows = [window("main-AppWindow-1", visible: false), window("monitor-AppWindow-1", visible: false)]
        screen.dock.update()
        #expect(open == [true, false])
    }
}
