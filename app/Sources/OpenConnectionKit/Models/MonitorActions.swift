import Foundation
import PolicyCore

/// What the monitor's rows and log do to the rules: a verdict, then the simulation catches up.
@MainActor @Observable public final class MonitorActions {
    private let verdicts: TemporaryVerdicts
    private let simulation: Simulation
    private let monitor: MonitorScreenModel

    public init(verdicts: TemporaryVerdicts, simulation: Simulation, monitor: MonitorScreenModel) {
        self.verdicts = verdicts
        self.simulation = simulation
        self.monitor = monitor
    }

    public func apply(_ action: Action, to row: MonitorRow, for duration: VerdictDuration) {
        verdicts.apply(action: action, row: row, in: monitor, duration: duration)
        simulation.refresh()
    }
    public func allowTemporarily(_ connection: MonitorConnection) {
        verdicts.allowBlocked(connection, duration: .fiveMinutes)
        simulation.refresh()
    }
}
