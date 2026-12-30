import DNSResolver
import Foundation
import NetworkExtension
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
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
        provider.savedSettings = InMemorySavedSettings()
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

/// A start whose settings cannot be fetched runs on the system resolvers only until the service answers. The channel is never connected.
extension DNSProxyProviderTests {
    private func channelFree(_ source: LateSettingsSource, _ saved: InMemorySavedSettings, clock: ManualClock) -> XPCDNSProxyProvider {
        EntitlementBypass.install()
        let provider = XPCDNSProxyProvider()
        provider.makeSettingsSource = { source }
        provider.savedSettings = saved
        provider.makeServiceChannel = {
            try XPCDNSObservationSink(
                serviceName: "test.not.connected", daemonPin: .developer(team: "ABCDE12345", bundleIdentifier: "test.daemon"), clock: clock)
        }
        provider.settingsRetryInterval = 1
        provider.clock = clock
        return provider
    }
    private func runningOnSystemResolvers(
        _ source: LateSettingsSource, clock: ManualClock, saved: InMemorySavedSettings = InMemorySavedSettings()
    ) async throws -> XPCDNSProxyProvider {
        let provider = channelFree(source, saved, clock: clock)
        let started = Occurrence()
        provider.startProxy(options: nil) { error in
            #expect(error == nil, "the proxy runs without its settings")
            started.fulfill()
        }
        for attempt in 1..<DNSStoredSettingsFetch.attempts {
            await until("fetch \(attempt)") { source.attempts >= attempt }
            await clock.waitForSleepers(1)
            clock.advance(by: 1)
        }
        await started.wait(timeout: .seconds(5), "the start gives up and completes")
        #expect(provider.settingsInUse?.source == .system)
        return provider
    }
    private func encrypted() throws -> DNSProxySettings {
        var settings = DNSProxySettings(
            source: .explicit(primary: try ResolverEndpoint(kind: .tls, host: "192.0.2.8", serverName: "dot.example"), secondary: nil))
        settings.recordAttribution = false
        return settings
    }
    private func stop(_ provider: XPCDNSProxyProvider) async {
        let stopped = Occurrence()
        provider.stopProxy(with: .userInitiated) { stopped.fulfill() }
        await stopped.wait(timeout: .seconds(5), "the stop completes")
    }

    @Test("a proxy that started without its settings switches to them when the service answers")
    func aProxyThatStartedWithoutItsSettingsSwitchesToThemWhenTheServiceAnswers() async throws {
        let source = LateSettingsSource()
        let clock = ManualClock()
        let provider = try await runningOnSystemResolvers(source, clock: clock)
        let settings = try encrypted()
        source.answer = settings.dictionary()
        await clock.waitForSleepers(1)
        clock.advance(by: DNSStoredSettingsFetch.patientRetryInterval)
        await until("the stored settings are in use") { provider.settingsInUse == settings }
        await until("the fetch channel is closed") { source.invalidated }
        await stop(provider)
        #expect(provider.settingsInUse == nil)
    }

    @Test("a stop ends the wait for the settings")
    func aStopEndsTheWaitForTheSettings() async throws {
        let source = LateSettingsSource()
        let clock = ManualClock()
        let provider = try await runningOnSystemResolvers(source, clock: clock)
        await clock.waitForSleepers(1)
        await stop(provider)
        #expect(source.invalidated)
        #expect(provider.settingsInUse == nil)
    }

    @Test("stored settings that cannot be used leave the proxy on the system resolvers")
    func storedSettingsThatCannotBeUsedLeaveTheProxyRunning() async throws {
        let source = LateSettingsSource()
        let clock = ManualClock()
        let provider = try await runningOnSystemResolvers(source, clock: clock)
        source.answer = ["schema": 999]
        await clock.waitForSleepers(1)
        clock.advance(by: DNSStoredSettingsFetch.patientRetryInterval)
        await until("the fetch channel is closed") { source.invalidated }
        #expect(provider.settingsInUse?.source == .system)
        await stop(provider)
    }
}

/// A start with a saved copy: the copy carries on while the service is down, and the service still has the last word.
extension DNSProxyProviderTests {
    private func startedWithSavedCopy(
        _ source: LateSettingsSource, _ saved: InMemorySavedSettings, options: DNSProxySettings? = nil, clock: ManualClock
    ) async -> XPCDNSProxyProvider {
        let provider = channelFree(source, saved, clock: clock)
        let started = Occurrence()
        provider.startProxy(options: options?.providerConfiguration()) { error in
            #expect(error == nil)
            started.fulfill()
        }
        await started.wait(timeout: .seconds(5), "a start with a saved copy does not wait out the attempts")
        return provider
    }

    @Test("with the service down the proxy starts at once on its saved settings, not on the system resolvers")
    func withTheServiceDownTheProxyStartsOnItsSavedSettings() async throws {
        let source = LateSettingsSource()
        let settings = try encrypted()
        let provider = await startedWithSavedCopy(source, InMemorySavedSettings(settings.dictionary()), clock: ManualClock())
        #expect(provider.settingsInUse == settings)
        await stop(provider)
    }

    @Test("when the service answers with other settings the proxy switches and saves them")
    func theServicesSettingsReplaceTheSavedCopy() async throws {
        let source = LateSettingsSource()
        let clock = ManualClock()
        let saved = InMemorySavedSettings(try encrypted().dictionary())
        let provider = await startedWithSavedCopy(source, saved, clock: clock)
        var newer = try encrypted()
        newer.queryTimeout = 3
        source.answer = newer.dictionary()
        await clock.waitForSleepers(1)
        clock.advance(by: DNSStoredSettingsFetch.patientRetryInterval)
        await until("the newer settings are in use") { provider.settingsInUse == newer }
        #expect(try DNSProxySettings(options: [DNSProxySettings.optionsKey: try #require(saved.load())]) == newer)
        await stop(provider)
    }

    @Test("when the service answers with the same settings the running proxy is kept")
    func theSameSettingsKeepTheRunningProxy() async throws {
        let source = LateSettingsSource()
        let clock = ManualClock()
        let settings = try encrypted()
        let provider = await startedWithSavedCopy(source, InMemorySavedSettings(settings.dictionary()), clock: clock)
        let before = engine(of: provider)
        source.answer = settings.dictionary()
        await clock.waitForSleepers(1)
        clock.advance(by: DNSStoredSettingsFetch.patientRetryInterval)
        await until("the fetch channel is closed") { source.invalidated }
        #expect(engine(of: provider) === before)
        await stop(provider)
    }

    @Test("changed settings replace the ones of the running proxy, and a service that does not answer changes nothing")
    func changedSettingsReplaceTheOnesOfTheRunningProxy() async throws {
        let source = LateSettingsSource()
        let settings = try encrypted()
        source.answer = settings.dictionary()
        let saved = InMemorySavedSettings()
        let provider = await startedWithSavedCopy(source, saved, clock: ManualClock())
        source.answer = nil
        #expect(await !provider.adoptStoredSettings())
        #expect(provider.settingsInUse == settings)
        let plain = DNSProxySettings(source: .system)
        source.answer = plain.dictionary()
        // The start ends its own fetch a moment after it reported success, and one fetch runs at a time.
        await until("the settings were fetched again") { await provider.adoptStoredSettings() }
        #expect(provider.settingsInUse == plain)
        #expect(try DNSProxySettings(options: [DNSProxySettings.optionsKey: try #require(saved.load())]) == plain)
        await stop(provider)
        #expect(await !provider.adoptStoredSettings(), "a stopped proxy fetches nothing")
        #expect(provider.settingsInUse == nil)
    }

    /// Otherwise the service would see the old connection end before the new one says anything, and the app would show the proxy as gone.
    @Test("a change takes over only once its channel to the service answers, and with the profile active then")
    func aChangeTakesOverOnceItsChannelAnswers() async throws {
        let source = LateSettingsSource()
        let settings = try encrypted()
        source.answer = settings.dictionary()
        let clock = ManualClock()
        let provider = await startedWithSavedCopy(source, InMemorySavedSettings(), clock: clock)
        let service = ScriptedProviderService()
        service.profile = .silent
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(AuditProcessIdentity.currentProcessAuditToken())
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        provider.makeServiceChannel = { XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: pin, clock: clock) }
        source.answer = DNSProxySettings(source: .system).dictionary()
        let change = Task { await until("the settings were fetched again") { await provider.adoptStoredSettings() } }
        await until("the new channel asks for the profile") { service.heldCount == 1 }
        #expect(provider.settingsInUse == settings, "the old proxy answers meanwhile")
        let work = try WireCoding.encoder.encode(ActiveDNSProfileReply(profileID: "work", changedAt: nil))
        service.profile = .reply(work, nil)
        service.releaseHeld(work, nil)
        await change.value
        #expect(provider.settingsInUse?.source == .system)
        #expect(((engine(of: provider) as? DNSProxyEngine)?.handler.upstream as? DNSRoutedUpstream)?.activeProfile == "work")
        await stop(provider)
    }

    @Test("another active profile in the settings keeps the running proxy")
    func anotherActiveProfileKeepsTheRunningProxy() async throws {
        let source = LateSettingsSource()
        var settings = try encrypted()
        source.answer = settings.dictionary()
        let provider = await startedWithSavedCopy(source, InMemorySavedSettings(), clock: ManualClock())
        let before = engine(of: provider)
        settings.activeProfile = "work"
        source.answer = settings.dictionary()
        await until("the settings were fetched again") { await provider.adoptStoredSettings() }
        #expect(engine(of: provider) === before)
        await stop(provider)
    }

    @Test("a start that gets the settings from the service saves them for next time")
    func aStartThatGetsTheSettingsSavesThem() async throws {
        let source = LateSettingsSource()
        let settings = try encrypted()
        source.answer = settings.dictionary()
        let saved = InMemorySavedSettings()
        let provider = await startedWithSavedCopy(source, saved, clock: ManualClock())
        #expect(provider.settingsInUse == settings)
        #expect(saved.saves == 1)
        await stop(provider)
    }

    @Test("a saved copy this version cannot use counts as none")
    func anUnusableSavedCopyCountsAsNone() async throws {
        let source = LateSettingsSource()
        let provider = try await runningOnSystemResolvers(source, clock: ManualClock(), saved: InMemorySavedSettings(["schema": 999]))
        #expect(provider.settingsInUse?.source == .system)
        await stop(provider)
    }

    @Test("settings macOS passes to the start are the oldest ones and count only when there are no others")
    func theSettingsMacOSPassesCountLast() async throws {
        let (fromMacOS, saved) = (DNSProxySettings(source: .system), try encrypted())
        var stored = saved
        stored.queryTimeout = 3
        let source = LateSettingsSource()
        source.answer = stored.dictionary()
        let asked = await startedWithSavedCopy(source, InMemorySavedSettings(saved.dictionary()), options: fromMacOS, clock: ManualClock())
        #expect(asked.settingsInUse == stored, "the service's")
        await stop(asked)
        let copied = await startedWithSavedCopy(LateSettingsSource(), InMemorySavedSettings(saved.dictionary()), options: fromMacOS, clock: ManualClock())
        #expect(copied.settingsInUse == saved, "with the service down the proxy's own copy")
        await stop(copied)
        let alone = await startedWithSavedCopy(LateSettingsSource(), InMemorySavedSettings(), options: saved, clock: ManualClock())
        #expect(alone.settingsInUse == saved, "without a copy the ones macOS passes, at once")
        await stop(alone)
    }

    @Test("an answer the proxy cannot use does not stop it from starting on its saved settings, and does not replace them")
    func anUnusableAnswerStartsTheSavedSettings() async throws {
        let source = LateSettingsSource()
        source.answer = ["schema": 999]
        let settings = try encrypted()
        let saved = InMemorySavedSettings(settings.dictionary())
        let provider = await startedWithSavedCopy(source, saved, clock: ManualClock())
        #expect(provider.settingsInUse == settings)
        await until("the fetch channel is closed") { source.invalidated }
        #expect(source.attempts == 1, "the service did answer, so it is not asked over and over")
        #expect(saved.saves == 0)
        source.answer = DNSProxySettings(source: .system).dictionary()
        await until("later settings are taken") { await provider.adoptStoredSettings() }
        #expect(provider.settingsInUse?.source == .system)
        await stop(provider)
    }

    private func engine(of provider: XPCDNSProxyProvider) -> AnyObject? {
        Mirror(reflecting: provider).children.first { $0.label == "engine" }.flatMap { Mirror(reflecting: $0.value).children.first?.value as AnyObject? }
    }
}

final class InMemorySavedSettings: DNSSavedSettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Any]?
    private var count = 0
    init(_ stored: [String: Any]? = nil) { self.stored = stored }
    var saves: Int { lock.withLock { count } }
    func load() -> [String: Any]? { lock.withLock { stored } }
    func save(_ settings: [String: Any]) {
        lock.withLock {
            stored = settings
            count += 1
        }
    }
}

/// Fails every fetch until the test sets `answer`.
private final class LateSettingsSource: DNSStoredSettingsSource, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Any]?
    private var count = 0
    private var isInvalidated = false
    var answer: [String: Any]? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    var attempts: Int { lock.withLock { count } }
    var invalidated: Bool { lock.withLock { isInvalidated } }
    func storedProxySettings() async throws -> [String: Any] {
        try lock.withLock {
            count += 1
            guard let stored else { throw DNSProxyError.serviceUnavailable }
            return stored
        }
    }
    func invalidate() { lock.withLock { isInvalidated = true } }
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
