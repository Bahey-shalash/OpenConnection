import Foundation
import Observation

/// Opens what a clicked notification is about, and takes the notification of a question away once nobody waits for the answer.
@MainActor final class NotificationRouter {
    private let navigator: Navigator
    private let alerts: AlertCoordinator
    private let destinations: DestinationsScreenModel
    private let notifier: any UserNotifying
    private var waiting: Set<UUID> = []

    init(
        navigator: Navigator, alerts: AlertCoordinator, destinations: DestinationsScreenModel, notifier: any UserNotifying
    ) {
        self.navigator = navigator
        self.alerts = alerts
        self.destinations = destinations
        self.notifier = notifier
        notifier.onClick = { [weak self] in self?.open($0) }
        watch()
    }

    func open(_ target: NotificationTarget) {
        switch target {
        case .question(let id, let app):
            let pending = alerts.queue.pending
            if let id, !pending.contains(where: { $0.id == id }) { return openPage(app.map { .app(path: $0) } ?? .history()) }
            guard !pending.isEmpty else { return openPage(.history()) }
            if let id { alerts.bringForward(id) }
            navigator.answerNow(alerts)
        case .app, .history, .onlineLists, .profiles: openPage(target)
        }
    }
    private func openPage(_ target: NotificationTarget) {
        switch target {
        case .app(let path): navigator.open(.apps(path))
        case .history(let search):
            navigator.open(.destinations, narrowing: { [destinations] in if !search.isEmpty { destinations.state.search = search } })
        case .onlineLists: navigator.open(.subscriptions())
        case .profiles: navigator.open(.profiles)
        case .question: return
        }
        navigator.activator()
    }

    /// The questions that left the queue lose their notifications, and with the last one the notification that names none.
    private func watch() {
        let now = withObservationTracking {
            Set(alerts.queue.pending.map(\.id))
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        var gone = waiting.subtracting(now).map { NotificationKind.connectionAlert.place(slot: nil, target: .question($0)).identifier }
        if now.isEmpty, !waiting.isEmpty { gone.append(NotificationKind.connectionAlert.rawValue) }
        waiting = now
        if !gone.isEmpty { notifier.withdraw(identifiers: gone) }
    }
}
