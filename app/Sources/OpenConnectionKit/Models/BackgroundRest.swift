import Clocks
import Foundation
import Observation

/// Brings the app back to the cost of a fresh start after its last window closed. It runs all day for the menu bar item and the questions, and
/// needs no pages, maps or lists for that.
///
/// Seconds after the closing it lets go of what the pages showed. Then, if macOS still charges it for more than a fresh start, a new copy of
/// the app takes its place (`RenewalPolicy`): between two keystrokes, when nothing is under way, without a window and without coming to the
/// front. The panel, a question and the word after a click cost memory too, so the same happens a little after they closed. Protection does
/// not notice: it is in the background service, which keeps a question that arrives in between for its half minute and hands it to the new
/// copy.
@MainActor @Observable public final class BackgroundRest {
    /// Closed windows drop their content while this is true. It is built again when a window opens.
    public private(set) var isResting = false
    /// One of the app's own windows is open. The panel and a question do not count.
    public private(set) var hasWindow = true
    /// This copy of the app is the one that works. False while it waits for the copy it replaces to leave.
    public private(set) var isInCharge: Bool
    /// The process this one replaces.
    public let predecessor: Int32?

    /// Seconds after the closing until the pages' data goes, and until a renewal is considered.
    static let release: TimeInterval = 3, renewal: TimeInterval = 6
    /// The same after the panel or a question closed: the person may well click the item again, which is gone for a moment during the change.
    static let renewalAfterPanel: TimeInterval = 30
    /// Seconds between two looks for a quiet moment, and how long nobody has touched the Mac in one.
    static let retry: TimeInterval = 3, quiet: TimeInterval = 1
    /// How long nobody has touched it after the panel or a question. The person just used the menu bar, and would see its item go and come back.
    static let quietAfterPanel: TimeInterval = 60
    /// When a start without a window has settled and its footprint is measured.
    static let settled: TimeInterval = 15
    /// How long the new copy waits for the old one to leave.
    static let patience: TimeInterval = 20

    /// Lets go of what the pages showed.
    @ObservationIgnored var onRest: () -> Void = {}
    /// The first window opened after a time without one.
    @ObservationIgnored var onWindow: () -> Void = {}
    /// Something is under way that would be lost or cut short with the process.
    @ObservationIgnored var isBusy: () -> Bool = { false }
    /// Saves what is not saved yet and adds what the new copy has to know.
    @ObservationIgnored var handOver: (inout RenewalNote) async -> Void = { _ in }
    /// Seconds after the closing until a renewal is considered; OPENCONNECTION_RENEW_AFTER shortens it for checks in a test machine.
    @ObservationIgnored var renewsAfter = BackgroundRest.renewal
    @ObservationIgnored private(set) var policy = RenewalPolicy()

    private let process: any AppProcess
    private let notes: RenewalNoteFile
    private let clock: any WallClock
    private let switches: DevelopmentSwitches
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var isWindingDown = false
    /// The pages' data went since the last closing. What closes later starts anew: the wait for a quiet moment can take hours.
    @ObservationIgnored private var hasLetGo = false

    init(process: any AppProcess, notes: RenewalNoteFile, clock: any WallClock, predecessor: Int32?, switches: DevelopmentSwitches) {
        self.process = process
        self.notes = notes
        self.clock = clock
        self.predecessor = predecessor
        self.switches = switches
        isInCharge = predecessor == nil
        if let seconds = switches["OPENCONNECTION_RENEW_AFTER"].flatMap(TimeInterval.init), seconds > 0 { renewsAfter = seconds }
    }

    // MARK: windows

    /// The app started without a window: what it uses once it has settled is what a renewal would bring it back to.
    public func startedWithoutWindow() {
        hasWindow = false
        work?.cancel()
        work = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.settled)) != nil, let self else { return }
            self.policy.measured(fresh: self.process.footprint)
        }
    }
    /// The first of the app's windows opened, or the last one closed.
    public func windowsChanged(open: Bool) {
        guard open != hasWindow else { return }
        hasWindow = open
        if open {
            work?.cancel()
            isWindingDown = false
            isResting = false
            onWindow()
        } else {
            startWindingDown(renewsAfter: renewsAfter, quiet: Self.quiet)
        }
    }
    /// The panel, a question or another small window closed. With one of the app's own windows open, or closed just now, there is nothing to do.
    public func smallWindowClosed() {
        guard !hasWindow, !isWindingDown || hasLetGo else { return }
        startWindingDown(renewsAfter: max(renewsAfter, Self.renewalAfterPanel), quiet: Self.quietAfterPanel)
    }
    /// A window is about to open. Its content is there before the window is.
    func wake() { isResting = false }

    private func startWindingDown(renewsAfter: TimeInterval, quiet: TimeInterval) {
        work?.cancel()
        (isWindingDown, hasLetGo) = (true, false)
        work = Task { [weak self] in
            await self?.windDown(renewsAfter: renewsAfter, quiet: quiet)
            if !Task.isCancelled { self?.isWindingDown = false }
        }
    }
    private func windDown(renewsAfter: TimeInterval, quiet: TimeInterval) async {
        let release = min(Self.release, renewsAfter)
        guard (try? await clock.sleep(for: release)) != nil else { return }
        isResting = true
        onRest()
        process.letGoOfMemory()
        hasLetGo = true
        guard (try? await clock.sleep(for: renewsAfter - release)) != nil else { return }
        while policy.isWorthIt(at: process.footprint) {
            // One try for each closing, whatever comes of it.
            let untouched = process.secondsSinceInput
            if untouched >= quiet, !isOccupied { return await renew() }
            guard (try? await clock.sleep(for: max(Self.retry, quiet - untouched))) != nil else { return }
        }
    }

    // MARK: the old copy

    private var isOccupied: Bool { isBusy() || process.showsDialog }

    private func renew() async {
        do {
            var note = RenewalNote(process: process.identifier, footprint: process.footprint)
            await handOver(&note)
            try notes.write(note)
            let successor = try await process.startSuccessor(
                arguments: RenewalArgument.arguments(from: process.identifier), environment: RenewalArgument.environment(from: switches))
            // A question or a window came while the new copy started. This one has it on screen, so it stays.
            guard !Task.isCancelled, !hasWindow, !isOccupied else {
                successor.dismiss()
                return notes.remove()
            }
            process.quit()
        } catch { notes.remove() }
    }

    // MARK: the new copy

    /// Waits until the copy this one replaces has left and returns what it left. Until then there is no menu bar item, no connection to the
    /// service and nothing written. When the old copy stays, it goes on working and this one quits: then the answer is `leave`.
    func takeOver() async -> TakeOver {
        guard let predecessor else { return .work(nil) }
        let deadline = clock.uptime() + Self.patience
        while process.isRunning(predecessor) {
            guard clock.uptime() < deadline, (try? await clock.sleep(for: 0.1)) != nil else {
                process.quit()
                return .leave
            }
        }
        let note = notes.take(from: predecessor)
        policy.before = note?.footprint
        isInCharge = true
        return .work(note)
    }
    enum TakeOver: Equatable { case work(RenewalNote?), leave }
}
