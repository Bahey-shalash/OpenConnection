import Clocks
import PolicyService

/// Switches protection on again the moment its pause is over, whether or not the app is open. It sleeps until then, and without a pause until
/// the settings change. It counts the seconds as well as watching the date, so a clock that is set back does not make it late.
/// The seconds the Mac sleeps count.
final class PauseEnd: HostService {
    /// How late it may be, so that macOS can let it share a wakeup.
    private static let tolerance: Double = 1

    private let configuration: ConfigurationService
    private let clock: any WallClock
    private let news: WakeableSleep
    private let loop: ScheduledLoop

    init(configuration: ConfigurationService, changes: ServiceChangeHub, clock: any WallClock) {
        self.configuration = configuration
        self.clock = clock
        news = WakeableSleep(clock: clock)
        loop = ScheduledLoop(clock: clock)
        changes.observe { [news] kinds in if kinds.contains(.settings) { news.wake() } }
    }

    func start() {
        loop.start { [configuration, news, clock] in
            while !Task.isCancelled {
                let end = await configuration.endPauseIfDue()
                let elapsed = end.map { clock.elapsed() + $0.timeIntervalSince(clock.now()) } ?? .infinity
                await news.sleep(untilElapsed: elapsed, or: end, tolerance: Self.tolerance)
            }
        }
    }
    func stop() async { await loop.stop() }
}
