import Clocks
import Foundation
import PolicyCore
import PolicyWire

/// Takes what a person picked for a Focus from macOS to the service, which decides by it, and brings the questions back that waited for its end.
/// Nothing runs for this: macOS calls the app when a Focus changes and starts it when it is closed.
@MainActor public final class FocusFollower {
    /// What macOS says the Focus asks for now; nil when it does not say. Set by the app, which alone knows the App Intent. Asked only on a Mac where
    /// a Focus was used with OpenConnection before.
    public var current: (@MainActor () async -> FocusChoice?)?
    private let store: RuleStore
    private let alerts: AlertCoordinator
    private let clock: any WallClock
    /// What the service was not told yet, because it was not connected.
    private var undelivered: (choice: FocusChoice, at: TimeInterval)?
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// The app starts for a Focus and needs a moment until the service answers.
    private static let patience: TimeInterval = 10

    init(store: RuleStore, alerts: AlertCoordinator, clock: any WallClock) {
        self.store = store
        self.alerts = alerts
        self.clock = clock
    }

    /// macOS reports a change. The empty choice is the end of the Focus. Returns once the service knows, or after a while without it; then it hears of
    /// it when it connects.
    public func changed(to choice: FocusChoice) async {
        undelivered = (choice, clock.now().timeIntervalSince1970)
        guard await serviceAnswers(within: Self.patience) else { return }
        await deliver()
    }
    /// The profiles a Focus can use, and whether the service confirmed them. Without it they are the ones the app saw last.
    public func profiles() async -> (all: [Profile], areCurrent: Bool) {
        let areCurrent = await serviceAnswers(within: Self.patience)
        return (store.profiles, areCurrent)
    }

    /// The service is connected.
    func attached() async {
        guard store.isRemote else { return }
        for call in waiting.values { call.resume() }
        waiting = [:]
        if undelivered != nil { return await deliver() }
        guard let known = await store.mirror.readFocus(), known.changedAt != nil else { return }
        // The Focus may have changed while nothing could tell the service. Asked from here on, so a change that arrives meanwhile is newer.
        let asked = clock.now().timeIntervalSince1970
        if let choice = await current?(), choice != known.choice {
            await send(choice, at: asked)
        } else {
            await review(known)
        }
    }

    private func deliver() async {
        guard let change = undelivered else { return }
        if await send(change.choice, at: change.at), undelivered?.at == change.at { undelivered = nil }
    }
    @discardableResult private func send(_ choice: FocusChoice, at time: TimeInterval) async -> Bool {
        guard let status = await store.mirror.setFocus(choice, at: time) else { return false }
        await review(status)
        return true
    }
    /// Brings the questions of a Focus that no longer holds them into the queue.
    private func review(_ status: FocusStatus) async {
        guard !status.choice.holdsQuestions, status.heldQuestions > 0 else { return }
        alerts.review(await store.mirror.takeHeldQuestions().map(AlertRequest.init(prompt:)))
    }

    private func serviceAnswers(within seconds: TimeInterval) async -> Bool {
        guard !store.isRemote else { return true }
        let id = UUID()
        let limit = Task {
            try? await clock.sleep(for: seconds)
            waiting.removeValue(forKey: id)?.resume()
        }
        await withCheckedContinuation { waiting[id] = $0 }
        limit.cancel()
        return store.isRemote
    }
}
