import Clocks
import Foundation
import PolicyService
import ProcessIdentityBoundary

/// Deletes rules that ended while the daemon runs. Seldom, because each deletion writes the whole configuration, and with no hurry: a rule
/// stops counting the moment it ends, whether or not it is still in the list. After the Mac slept through the time it runs right away.
final class EndedRulesCleanup: HostService {
    private let configuration: ConfigurationService
    private let liveness: any ProcessLivenessChecking
    private let clock: any WallClock
    private let loop: ScheduledLoop

    init(configuration: ConfigurationService, liveness: any ProcessLivenessChecking, clock: any WallClock) {
        self.configuration = configuration
        self.liveness = liveness
        self.clock = clock
        loop = ScheduledLoop(clock: clock)
    }

    func start() {
        loop.start { [configuration, liveness, clock, loop] in
            while !Task.isCancelled {
                await configuration.removeEndedRules(bootID: BootIdentity.current(), liveness: liveness)
                await loop.sleep(until: clock.now().addingTimeInterval(HostPolicy.endedRulesInterval))
            }
        }
    }
    func stop() async { await loop.stop() }
}
