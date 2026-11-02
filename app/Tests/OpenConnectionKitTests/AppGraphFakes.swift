@testable import OpenConnectionKit

extension AppGraph {
    /// Starts the simulation on its one flow and returns a function that says how many times it has been re-evaluated since.
    @MainActor func countingSimulationRefreshes() -> () -> Int {
        simulation.simulate()
        var count = 0
        simulation.onDecision = { _, _ in count += 1 }
        return { count }
    }
}
