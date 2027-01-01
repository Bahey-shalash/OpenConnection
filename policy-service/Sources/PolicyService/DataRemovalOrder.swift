import Clocks
import Foundation
import Synchronization

/// The owner's word that everything this service keeps goes away with it: its files and the key that opens them. The app gives it at the end of
/// an uninstall, right before macOS stops the service for good, and the service acts on it as the last thing it does. Nothing is deleted
/// while the service runs, and an uninstall that stops half way leaves everything as it was.
///
/// It is kept in memory and holds for a minute only, and the app takes it back when the service stays after all: a service that macOS stops
/// later, for a restart or an update, keeps its data.
public final class DataRemovalOrder: Sendable {
    public static let lasts: TimeInterval = 60
    private let clock: any WallClock
    private let until = Mutex<TimeInterval?>(nil)

    public init(clock: any WallClock) { self.clock = clock }

    public func give() { until.withLock { $0 = clock.elapsed() + Self.lasts } }
    public func takeBack() { until.withLock { $0 = nil } }
    /// Whether the order was given and still holds.
    public var stands: Bool { until.withLock { $0.map { clock.elapsed() < $0 } ?? false } }
}
