import Foundation
import PortsTestSupport
import Synchronization
import Testing

@testable import DNSProxyCore

/// `DNSActiveProfileWatcher` with a service that says when its state changes: the watcher leaves one question open and does not wake.
extension DNSActiveProfileWatcherTests {
    /// A service whose state a test sets. It answers an open question when the state becomes another one, or fails all of them.
    private final class ToldSource: DNSActiveProfileSource {
        private struct Service {
            var state = DNSServiceState(activeProfile: nil, settingsRevision: 1, stateID: "0")
            var isReachable = true
            var asked = 0
            var open: [CheckedContinuation<DNSServiceState?, Never>] = []
        }
        private let service = Mutex(Service())
        var asked: Int { service.withLock { $0.asked } }
        var openCount: Int { service.withLock { $0.open.count } }

        func set(_ state: DNSServiceState) {
            let open = service.withLock { service in
                service.state = state
                service.isReachable = true
                defer { service.open = [] }
                return service.open
            }
            for call in open { call.resume(returning: state) }
        }
        func fail() {
            let open = service.withLock { service in
                service.isReachable = false
                defer { service.open = [] }
                return service.open
            }
            for call in open { call.resume(returning: nil) }
        }
        func currentState() async throws -> DNSServiceState {
            let state = service.withLock { service in
                service.asked += 1
                return service.isReachable ? service.state : nil
            }
            guard let state else { throw DNSRoutingError.noSystemResolver }
            return state
        }
        func nextState(after stateID: String) async throws -> DNSServiceState {
            let answer = await withCheckedContinuation { (call: CheckedContinuation<DNSServiceState?, Never>) in
                let now = service.withLock { service -> DNSServiceState?? in
                    service.asked += 1
                    guard service.isReachable else { return .some(nil) }
                    if service.state.stateID != stateID { return service.state }
                    service.open.append(call)
                    return nil
                }
                if let now { call.resume(returning: now) }
            }
            guard let answer else { throw DNSRoutingError.noSystemResolver }
            return answer
        }
    }
    private func router(_ profile: String?) -> DNSRoutedUpstream {
        DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: profile, systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
    }

    /// Pins R-30: the proxy asked every two seconds which profile is active.
    @Test("a watcher that is told of changes never wakes by itself, and applies one at once", .timeLimit(.minutes(1)))
    func aToldWatcherWaits() async {
        let clock = ManualClock()
        let source = ToldSource()
        let router = router("home")
        let answers = Mutex(0)
        let watcher = DNSActiveProfileWatcher(source: source, router: router, clock: clock, onAnswer: { answers.withLock { $0 += 1 } })
        watcher.start()
        await until("the question is open") { source.openCount == 1 }
        #expect(router.activeProfile == nil)
        #expect(clock.sleeperCount == 0, "nothing to wake for")
        source.set(DNSServiceState(activeProfile: "work", settingsRevision: 1, stateID: "1"))
        await until("the next question is open") { source.openCount == 1 }
        #expect(router.activeProfile == "work")
        #expect(source.asked == 3)
        #expect(answers.withLock { $0 } == 2)
        watcher.stop()
        source.fail()
        await until("the loop ends") { source.openCount == 0 }
    }

    @Test("a service that went away is asked again every two seconds, from the start, and one answer is enough", .timeLimit(.minutes(1)))
    func aLostServiceIsFoundAgain() async {
        let clock = ManualClock()
        let source = ToldSource()
        let router = router(nil)
        let watcher = DNSActiveProfileWatcher(source: source, router: router, clock: clock)
        watcher.start()
        await until("the question is open") { source.openCount == 1 }
        source.fail()
        for _ in 0..<3 {
            await clock.waitForNextWake(in: 2)
            clock.advance(by: 2)
        }
        await clock.waitForNextWake(in: 2)
        #expect(source.asked == 5)
        // The new service has the same name for its state, so waiting on it would miss the profile.
        source.set(DNSServiceState(activeProfile: "work", settingsRevision: 1, stateID: "0"))
        clock.advance(by: 2)
        await until("the question is open again") { source.openCount == 1 }
        #expect(router.activeProfile == "work")
        #expect(clock.sleeperCount == 0)
        watcher.stop()
        source.fail()
    }

    @Test("settings that could not be fetched are asked for again after a pause, without any news", .timeLimit(.minutes(1)))
    func unfetchedSettingsAreTriedAgain() async {
        let clock = ManualClock()
        let source = ToldSource()
        let fetches = Mutex(0)
        let watcher = DNSActiveProfileWatcher(
            source: source, router: router(nil), clock: clock,
            settingsChanged: {
                fetches.withLock {
                    $0 += 1
                    return $0 == 3
                }
            })
        watcher.start()
        for _ in 0..<2 {
            await clock.waitForNextWake(in: 2)
            clock.advance(by: 2)
        }
        await until("the question is open") { source.openCount == 1 }
        #expect(fetches.withLock { $0 } == 3)
        watcher.stop()
        source.fail()
    }
}
