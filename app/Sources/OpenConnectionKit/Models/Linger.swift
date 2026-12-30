import Clocks

/// How long a row stays lit after something was put there. False when the wait was cut short by the next one.
enum Linger {
    static func onNewRow(_ clock: any WallClock = SystemClock()) async -> Bool { (try? await clock.sleep(for: 2)) != nil }
}
