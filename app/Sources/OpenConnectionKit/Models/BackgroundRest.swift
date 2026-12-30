import Clocks
import Foundation
import Observation

/// Brings the app back to the cost of a fresh start after its last window closed. It runs all day for the menu bar item and the questions, and
/// needs no pages, maps or lists for that.
///
/// A minute after the closing it lets go of what the pages showed. Some minutes later, if macOS still charges it for much more than a fresh
/// start, a new copy of the app takes its place (`RenewalPolicy`): at a moment when nobody touches the Mac and nothing is under way, without
/// a window and without coming to the front. Protection does not notice: it is in the background service, which keeps a question that arrives
/// in between for its half minute and hands it to the new copy.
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
    static let release: TimeInterval = 60, renewal: TimeInterval = 300
    /// Seconds between two looks for a quiet moment, and how long nobody has touched the Mac in one.
    static let retry: TimeInterval = 60, quiet: TimeInterval = 30
    /// When a start without a window has settled and its footprint is measured.
    static let settled: TimeInterval = 60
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
    private let environment: [String: String]
    @ObservationIgnored private var work: Task<Void, Never>?

    init(process: any AppProcess, notes: RenewalNoteFile, clock: any WallClock, predecessor: Int32?, environment: [String: String]) {
        self.process = process
        self.notes = notes
        self.clock = clock
        self.predecessor = predecessor
        self.environment = environment
        isInCharge = predecessor == nil
        if let seconds = environment["OPENCONNECTION_RENEW_AFTER"].flatMap(TimeInterval.init), seconds > 0 { renewsAfter = seconds }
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
        work?.cancel()
        if open {
            isResting = false
            onWindow()
        } else {
            work = Task { [weak self] in await self?.windDown() }
        }
    }
    /// A window is about to open. Its content is there before the window is.
    func wake() { isResting = false }

    private func windDown() async {
        let release = min(Self.release, renewsAfter)
        guard (try? await clock.sleep(for: release)) != nil else { return }
        isResting = true
        onRest()
        process.letGoOfMemory()
        guard (try? await clock.sleep(for: renewsAfter - release)) != nil else { return }
        while policy.isWorthIt(at: process.footprint) {
            // One try for each closing, whatever comes of it.
            if process.secondsSinceInput >= Self.quiet, !isOccupied { return await renew() }
            guard (try? await clock.sleep(for: Self.retry)) != nil else { return }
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
                arguments: RenewalArgument.arguments(from: process.identifier), environment: RenewalArgument.environment(from: environment))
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
