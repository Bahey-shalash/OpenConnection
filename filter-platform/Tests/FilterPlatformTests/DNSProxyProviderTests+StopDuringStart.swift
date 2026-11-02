import Foundation
import NetworkExtension
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// A stop that arrives while `startProxy` is still fetching its stored settings (BUG-PLAT-04): the fetch ends, the start completes
/// with `stopped` before the stop completes, and nothing is built afterwards. Time is a `ManualClock`.
extension DNSProxyProviderTests {
    private func provider(_ source: ScriptedSettingsSource, clock: ManualClock) -> XPCDNSProxyProvider {
        EntitlementBypass.install()
        let provider = XPCDNSProxyProvider()
        provider.makeSettingsSource = { source }
        provider.settingsRetryInterval = 1
        provider.clock = clock
        return provider
    }
    /// Starts without options, waits for `fetches` fetch attempts, stops, and returns the order of the two completions.
    private func startThenStop(
        _ provider: XPCDNSProxyProvider, _ source: ScriptedSettingsSource, clock: ManualClock, afterFetches fetches: Int, inRetryPause: Bool = false
    ) async -> [String] {
        let events = EventList()
        let started = Occurrence()
        provider.startProxy(options: nil) { error in
            events.add("start: " + (error.map { "\($0)" } ?? "running"))
            started.fulfill()
        }
        // Each failed fetch is followed by the retry pause, which the test ends by moving the clock.
        for attempt in 1..<max(fetches, 1) {
            await until("fetch \(attempt)") { source.attempts >= attempt }
            await clock.waitForSleepers(1)
            clock.advance(by: 1)
        }
        await until("fetch \(fetches)") { source.attempts >= fetches }
        if inRetryPause { await clock.waitForSleepers(1) }
        #expect(source.attempts >= fetches, "the start was fetching its settings")
        let stopped = Occurrence()
        provider.stopProxy(with: .userInitiated) {
            events.add("stop")
            stopped.fulfill()
        }
        await started.wait(timeout: .seconds(5), "the start completes")
        await stopped.wait(timeout: .seconds(5), "the stop completes")
        return events.all
    }
    private func hasEngine(_ provider: XPCDNSProxyProvider) -> Bool {
        guard let engine = Mirror(reflecting: provider).children.first(where: { $0.label == "engine" })?.value else {
            preconditionFailure("XPCDNSProxyProvider no longer has an `engine`")
        }
        return Mirror(reflecting: engine).displayStyle == .optional && Mirror(reflecting: engine).children.count == 1
    }

    /// Pins BUG-PLAT-04: a stop during the pause between fetch attempts ends the retry loop; the start reports `stopped` first.
    @Test("a stop during the retry wait ends the start before the stop completes")
    func aStopDuringTheRetryWaitEndsTheStartBeforeTheStopCompletes() async {
        let source = ScriptedSettingsSource(answer: nil)
        let clock = ManualClock()
        let provider = provider(source, clock: clock)
        let events = await startThenStop(provider, source, clock: clock, afterFetches: 2, inRetryPause: true)
        #expect(events == ["start: stopped", "stop"])
        let attempts = source.attempts
        #expect(attempts < 15, "the loop did not run to its end")
        #expect(source.invalidated)
        #expect(!hasEngine(provider), "no proxy runs after the stop")
    }

    /// Pins BUG-PLAT-04: settings that arrive after the stop are not used to build a proxy.
    @Test("settings arriving after the stop start nothing")
    func settingsArrivingAfterTheStopStartNothing() async {
        var settings = DNSProxySettings(source: .system)
        settings.recordAttribution = false
        let source = ScriptedSettingsSource(answer: settings.dictionary())
        let clock = ManualClock()
        let provider = provider(source, clock: clock)
        let events = await startThenStop(provider, source, clock: clock, afterFetches: 1)
        #expect(events == ["start: stopped", "stop"])
        #expect(source.attempts == 1)
        #expect(!hasEngine(provider), "no proxy runs after the stop")
    }
}

/// The stored-settings channel: fails every fetch (`answer` nil), or holds the fetch until the channel is invalidated and
/// then answers, like a reply that was already on its way when the stop came.
private final class ScriptedSettingsSource: DNSStoredSettingsSource, @unchecked Sendable {
    private let lock = NSLock()
    private let answer: [String: Any]?
    private var count = 0
    private var isInvalidated = false
    private var held: CheckedContinuation<Void, Never>?
    init(answer: [String: Any]?) { self.answer = answer }
    var attempts: Int { lock.withLock { count } }
    var invalidated: Bool { lock.withLock { isInvalidated } }

    func storedProxySettings() async throws -> [String: Any] {
        lock.withLock { count += 1 }
        guard let answer else { throw DNSProxyError.serviceUnavailable }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isInvalidated {
                lock.unlock()
                continuation.resume()
                return
            }
            held = continuation
            lock.unlock()
        }
        return answer
    }
    func invalidate() {
        lock.lock()
        isInvalidated = true
        let waiting = held
        held = nil
        lock.unlock()
        waiting?.resume()
    }
}

private final class EventList: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    func add(_ event: String) { lock.withLock { events.append(event) } }
    var all: [String] { lock.withLock { events } }
}
