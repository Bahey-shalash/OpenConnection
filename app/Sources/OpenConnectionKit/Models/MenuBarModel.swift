import Clocks
import Foundation
import Observation
import PolicyCore

/// What the menu bar item shows and what a click on it does. The item itself is in `MenuBarItem`.
@MainActor @Observable public final class MenuBarModel {
    /// What the item looks like and says.
    struct Look: Equatable {
        var status: MenuBarStatus
        /// The traffic speed beside the octopus: none, the total, or what is sent over what is received.
        var figures: [String] = []
        /// What it says while the pointer rests on it.
        var tip = ""
        /// Its name for a screen reader.
        var name: String { ([status.accessibilityDescription] + (figures.isEmpty ? [] : [figures.joined(separator: ", ")])).joined(separator: ", ") }
    }
    enum Click {
        case primary
        /// With two fingers, the right button or Control held down.
        case secondary
        /// From the keyboard or a screen reader, which have one way to press.
        case pressed
    }
    /// Whether the app's current event is the click that is being answered. A press through the accessibility interface makes no event, and the
    /// last one of the app is then still the current one.
    static func isClick(at time: TimeInterval, now: TimeInterval, answered: TimeInterval?) -> Bool { time != answered && now - time <= clickLasts }
    /// Seconds, with room for a Mac that is busy.
    static let clickLasts: TimeInterval = 2
    enum Answer: Equatable { case turnOff, turnOn, unblock, answerQuestion, openPanel, openMenu }

    private let controls: QuickControls
    private let alerts: AlertCoordinator
    private let monitor: MonitorScreenModel
    private let home: HomeModel
    private let repository: RuleRepository
    private let settings: SettingsStore
    private let isInCharge: () -> Bool
    /// The denial whose moment is over. On a quiet Mac nothing else would draw the item again, and it would keep squinting.
    private var seen: Date?
    @ObservationIgnored private var flash: (denial: Date, end: Task<Void, Never>)?

    init(
        controls: QuickControls, alerts: AlertCoordinator, monitor: MonitorScreenModel, home: HomeModel, repository: RuleRepository, settings: SettingsStore,
        isInCharge: @escaping () -> Bool
    ) {
        self.controls = controls
        self.alerts = alerts
        self.monitor = monitor
        self.home = home
        self.repository = repository
        self.settings = settings
        self.isInCharge = isInCharge
    }

    /// A copy of the app that waits for the one before it to leave shows no second item.
    var isShown: Bool { settings.settings.general.showMenuBarExtra && isInCharge() }
    /// The person dragged the item out of the menu bar.
    func wasRemoved() { settings.settings.general.showMenuBarExtra = false }

    var clickSwitches: Bool { settings.settings.controlCenter.clickSwitchesProtection }
    /// What a click did is still so. Its callout goes when it was taken back, there or anywhere else.
    func stillHolds(_ answer: Answer) -> Bool {
        switch answer {
        case .turnOff: controls.protection == .off
        case .unblock: !controls.blockAllTraffic && controls.filterEnabled
        case .turnOn, .answerQuestion, .openPanel, .openMenu: true
        }
    }
    func bringUpQuestion(in navigator: Navigator) { navigator.answerNow(alerts) }

    var look: Look {
        let choices = settings.settings.controlCenter
        let status = MenuBarStatus(
            protection: controls.protection, inactivityWarning: choices.inactivityWarning, hasPendingAlert: !alerts.queue.pending.isEmpty,
            operationMode: controls.operationMode, silentModeSymbol: choices.silentModeSymbol, flashOnBlocked: choices.flashOnBlocked,
            justBlocked: newDenial != nil, everythingBlocked: controls.everythingBlocked || controls.isHeldClosed)
        return Look(status: status, figures: figures(choices), tip: tip)
    }
    private func figures(_ choices: AppSettings.ControlCenter) -> [String] {
        guard choices.showsRate else { return [] }
        let rate = rate
        let bits = choices.rateUnit == .bits
        func perSecond(_ bytes: UInt64?) -> String { (bytes.map { ByteFormat.string($0, bits: bits) } ?? "–") + "/s" }
        return choices.menuBarStyle == .rates
            ? ["↑ " + perSecond(rate?.sent), "↓ " + perSecond(rate?.received)] : [perSecond(rate.map { $0.sent + $0.received })]
    }
    /// The bytes per second of now, or nil while nobody measures them: only the service does.
    var rate: (sent: UInt64, received: UInt64)? {
        guard controls.protection != .noService, !monitor.feed.recent.isEmpty else { return nil }
        return MenuBarRates.current(monitor.feed.recent, now: repository.now)
    }
    private var tip: String {
        let click =
            switch answer(to: .primary) {
            case .turnOff: tr("Click to turn protection off")
            case .turnOn: tr("Click to turn protection on")
            case .unblock: tr("Click to unblock everything")
            case .answerQuestion: tr("Click to answer the question")
            case .openPanel, .openMenu: nil as String?
            }
        return [home.headline, click, clickSwitches ? tr("Right-click for more") : nil].compactMap(\.self).joined(separator: "\n")
    }

    /// A plain click takes the shortest way, and only a real one: a press from the keyboard could mean either and opens the panel. So does a
    /// click that could switch nothing.
    func answer(to click: Click) -> Answer {
        guard clickSwitches else { return click == .secondary ? .openMenu : .openPanel }
        guard click == .primary, controls.canSwitch, !controls.protection.isBroken, controls.protection != .starting else { return .openPanel }
        // With the switch off nothing is checked once the block has ended, and that is what has to be said.
        if controls.blockAllTraffic { return controls.filterEnabled ? .unblock : .turnOff }
        if !controls.filterEnabled { return .turnOn }
        return alerts.queue.pending.isEmpty ? .turnOff : .answerQuestion
    }
    /// Does what the answer says, as far as it is about protection.
    func carryOut(_ answer: Answer) {
        switch answer {
        case .turnOff: controls.filterEnabled = false
        case .turnOn: controls.filterEnabled = true
        case .unblock: controls.blockAllTraffic = false
        case .answerQuestion, .openPanel, .openMenu: break
        }
    }

    /// The last denial while it is news, which counts from when the app hears of it: with no window open that is one reading of the connections
    /// later, and the poll can put that off well past `idleFullRefresh`. One from before the reading before, or from before the app started, is
    /// no news.
    private var newDenial: Date? {
        let now = repository.now
        guard let denial = home.lastUnexpectedDenial(now: now) else { return nil }
        let sinceLastReading = monitor.feed.connectionsReadBefore.map { denial > $0.addingTimeInterval(-MenuBarStatus.flashSeconds) } ?? false
        guard sinceLastReading || now.timeIntervalSince(denial) < monitor.feed.idleFullRefresh + MenuBarStatus.flashSeconds else { return nil }
        // An older one can be the last again, when the one after it was hidden. After the clock was set back `seen` says nothing.
        if let seen, denial == seen || denial < seen && seen <= now { return nil }
        return denial
    }
    /// Up to when the denials have had their moment here, for the copy of the app that replaces this one.
    var shownUpTo: Date? { [seen, flash?.denial].compactMap(\.self).max() }
    func alreadyShown(upTo time: Date) { seen = time }
    /// Ends the look of a new denial when its moment is over.
    func followDenials() {
        guard let denial = newDenial, denial != flash?.denial else { return }
        flash?.end.cancel()
        flash = (
            denial,
            Task { [weak self, clock = monitor.feed.clock] in
                guard (try? await clock.sleep(for: MenuBarStatus.flashSeconds)) != nil else { return }
                self?.seen = denial
            }
        )
    }
}
