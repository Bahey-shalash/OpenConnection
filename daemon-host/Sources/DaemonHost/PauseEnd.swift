import Clocks
import PolicyService

/// Switches protection on again the moment its pause is over, whether or not the app is open. It sleeps until then, and without a pause until
/// the settings change.
final class PauseEnd: HostService {
    /// How late it may be, so that macOS can let it share a wakeup.
    private static let tolerance: Double = 1

    private let configuration: ConfigurationService
    private let news: WakeableSleep
    private let loop: ScheduledLoop

    init(configuration: ConfigurationService, changes: ServiceChangeHub, clock: any WallClock) {
        self.configuration = configuration
        news = WakeableSleep(clock: clock)
        loop = ScheduledLoop(clock: clock)
        changes.observe { [news] kinds in if kinds.contains(.settings) { news.wake() } }
    }

    func start() {
        loop.start { [configuration, news] in
            while !Task.isCancelled {
                let end = await configuration.endPauseIfDue()
                await news.sleep(untilUptime: .infinity, or: end, tolerance: Self.tolerance)
            }
        }
    }
    func stop() async { await loop.stop() }
}
