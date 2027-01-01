import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// What the app makes of the service's reports about the network: one question for an unknown network, answers that are remembered, and a
/// notification for each switch.
@MainActor struct NetworkFollowerTests {
    private let notifier = RecordingNotifier()
    private let model: AppGraph
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() {
        model = AppGraph.testing(notifier: notifier)
        model.store.settings.profiles.automaticSwitching = true
    }

    private var network: NetworkFollower { model.network }
    private func snapshot(_ ssid: String?, gateway: String? = nil, router: String? = nil, settling: Bool? = nil, satisfied: Bool = true) -> NetworkSnapshot {
        NetworkSnapshot(
            satisfied: satisfied, interfaceName: "en0", interfaceKind: .wifi, gateway: gateway, routerHardwareAddress: router, isSettling: settling,
            ssid: ssid, observedAt: start)
    }
    /// The service's next report, as the mirror stores it.
    private func report(_ snapshot: NetworkSnapshot, _ outcome: NetworkSwitchOutcome = .noMatch, profile: String? = nil, switched: TimeInterval? = nil) {
        model.store.mirror.status.networkStatus = NetworkStatus(
            snapshot: snapshot, matchedProfileID: profile, outcome: outcome, switchedAt: switched.map { start.addingTimeInterval($0) })
    }
    private func pushed(_ kinds: String, _ sequence: Int) throws -> ChangeNotification {
        try WireCoding.decoder.decode(ChangeNotification.self, from: Data(#"{"sequence":\#(sequence),"kinds":[\#(kinds)]}"#.utf8))
    }

    // MARK: the question

    @Test("VoiceOver hears which network is new and what is asked about it", .shippedCatalogue())
    func spokenQuestionNamesTheNetwork() {
        report(snapshot("Library"))
        let spoken = network.naming(model.alerts.spokenQuestion)
        #expect(spoken.text == "A New Network. “Library”. What should happen whenever this Mac joins this network?")
        let other = SpokenNews.Item(key: "none", text: nil)
        #expect(network.naming(other) == other)
    }

    @Test("a push about an unknown network opens the question window without any other window, once for several reports")
    func aPushAboutAnUnknownNetworkOpensTheQuestionWindowOnce() async throws {
        var opened = 0
        var closed = 0
        let window = AlertWindowPresenter(kind: { [model] in model.alerts.queue.nextKind }, bringForward: {})
        window.attach(open: { _ in opened += 1 }, dismiss: { _ in closed += 1 })
        let backend = FakeBackend()
        await backend.holdSettings(try SettingsEnvelope(settings: model.store.settings, groups: [:], rules: [:]).encoded())
        await model.store.attach(backend)
        #expect(network.question == nil)
        await backend.setNetwork(NetworkStatus(snapshot: snapshot("Library"), outcome: .noMatch))
        await model.store.mirror.handleChange(try pushed(#""network""#, 1))
        #expect(network.question?.ssid == "Library")
        await until("the window opened") { opened == 1 }
        // Another push, a poll and a new gateway of the same network.
        await model.store.mirror.handleChange(try pushed(#""network""#, 2))
        await model.store.mirror.refreshStatus()
        await backend.setNetwork(NetworkStatus(snapshot: snapshot("Library", gateway: "10.0.0.1"), outcome: .noMatch))
        await model.store.mirror.handleChange(try pushed(#""network""#, 3))
        #expect(network.question?.gateway == "10.0.0.1")
        #expect(closed == 0)
        network.doNothing()
        await until("the window closed") { closed == 1 }
        #expect(opened == 1)
    }

    @Test("a question about a connection comes first")
    func aQuestionAboutAConnectionComesFirst() {
        report(snapshot("Library"))
        #expect(model.alerts.queue.nextKind == .newNetwork)
        model.alerts.enqueue(sampleRequest())
        #expect(model.alerts.queue.nextKind == .connection)
        model.alerts.dismissCurrent()
        #expect(model.alerts.queue.nextKind == .newNetwork)
    }

    @Test("it asks only where nothing is decided, and stops when the network or the setting changes")
    func itAsksOnlyWhereNothingIsDecided() throws {
        let home = try model.profiles.create(name: "Home", networks: [NetworkMatch(wifiSSID: "HomeNet")])
        report(snapshot("Library"))
        #expect(network.question != nil)
        report(snapshot("HomeNet"), .switched, profile: home.id, switched: 1)
        #expect(network.question == nil, "a known network")
        report(snapshot("Library"))
        report(snapshot(nil, satisfied: false), .offline)
        #expect(network.question == nil, "offline")
        report(snapshot("Library"))
        for action in UnknownNetworkAction.allCases where action != .ask {
            model.store.settings.profiles.unknownNetwork = action
            #expect(network.question == nil, "\(action)")
        }
        model.store.settings.profiles.unknownNetwork = .ask
        #expect(network.question != nil)
        model.store.settings.profiles.automaticSwitching = false
        #expect(network.question == nil)
        model.store.settings.profiles.automaticSwitching = true
        try model.profiles.addNetwork(NetworkMatch(wifiSSID: "Library"), to: home.id)
        #expect(network.question == nil, "linked by hand on the profile's page")
        model.store.mirror.status.clearLive()
        #expect(network.question == nil, "no service")
    }

    @Test("a question put off comes back at the next join, not while the Mac stays in the network")
    func aQuestionPutOffComesBackAtTheNextJoin() {
        report(snapshot("Library"))
        network.decideLater()
        #expect(network.question == nil)
        report(snapshot("Library"))
        #expect(network.question == nil)
        report(snapshot("Cafe"))
        #expect(network.question?.ssid == "Cafe")
        report(snapshot("Library"))
        #expect(network.question != nil, "joined again")
        network.decideLater()
        report(snapshot(nil, satisfied: false), .offline)
        report(snapshot("Library"))
        #expect(network.question != nil, "offline ends the stay as well")
    }

    // MARK: the answers

    @Test("a profile is turned on now and linked to the network")
    func aProfileIsTurnedOnAndLinked() throws {
        let work = try model.profiles.create(name: "Work")
        report(snapshot("Library", gateway: "10.0.0.1"))
        try network.turnOn(profileID: work.id)
        #expect(model.store.activeProfileID == work.id)
        #expect(model.store.profiles.first?.networks == [NetworkMatch(networkFingerprint: "gw:10.0.0.1", wifiSSID: "Library")])
        #expect(network.question == nil)
        #expect(model.store.settings.profiles.rememberedNetworks.entries.isEmpty)
    }

    @Test("both other answers are remembered, reach the service's settings and can be taken back")
    func theOtherAnswersAreRememberedForTheService() throws {
        let work = try model.profiles.create(name: "Work")
        try model.profiles.activate(work.id)
        report(snapshot("Library"))
        network.doNothing()
        #expect(network.question == nil)
        #expect(model.store.activeProfileID == work.id)
        report(snapshot("Airport"))
        try network.turnProfileOff()
        #expect(network.question == nil)
        #expect(model.store.activeProfileID == nil)
        report(snapshot("Library"))
        #expect(network.question == nil, "the next join does not ask")
        // The very bytes the app sends, read by the service's own reader.
        let sent = try SettingsEnvelope(settings: model.store.settings, groups: [:], rules: [:]).encoded()
        let service = ServiceSettings(json: sent).rememberedNetworks
        #expect(service.action(for: snapshot("Library").context) == .nothing)
        #expect(service.action(for: snapshot("Airport").context) == .deactivate)
        model.store.settings.profiles.rememberedNetworks.forget(NetworkMatch(wifiSSID: "Library"))
        #expect(network.question != nil, "forgotten while the Mac is there, so it asks")
    }

    @Test("a network that cannot be known again is answered for this stay only")
    func aNetworkThatCannotBeKnownAgainIsAnsweredForThisStay() throws {
        let work = try model.profiles.create(name: "Work")
        report(snapshot(nil))
        #expect(!network.remembersAnswer)
        try network.turnOn(profileID: work.id)
        #expect(model.store.activeProfileID == work.id)
        #expect(network.question == nil)
        #expect(model.store.profiles.first?.networks == [])
        report(snapshot(nil, satisfied: false), .offline)
        report(snapshot(nil))
        try network.turnProfileOff()
        #expect(model.store.activeProfileID == nil)
        #expect(network.question == nil)
        #expect(model.store.settings.profiles.rememberedNetworks.entries.isEmpty)
    }

    // MARK: routers with the same address (F-14)

    @Test("a network without a name is remembered by its router, not by the address many routers share")
    func aNetworkWithoutANameIsRememberedByItsRouter() throws {
        let home = try model.profiles.create(name: "Home")
        report(snapshot(nil, gateway: "192.168.1.1", router: "10:00:00:00:00:01"))
        #expect(network.remembersAnswer)
        try network.turnOn(profileID: home.id)
        #expect(
            model.store.profiles.first?.networks == [NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01")])
        #expect(network.question == nil)
        report(snapshot(nil, gateway: "192.168.1.1", router: "10:00:00:00:00:02"))
        #expect(network.question != nil, "another router with the same address")
        report(snapshot(nil, gateway: "192.168.1.1"))
        #expect(network.question != nil)
        #expect(!network.remembersAnswer, "the address alone would fit other networks too")
    }

    @Test("it does not ask while the router is still being found out, and a question put off stays so when it is known")
    func itWaitsForTheRouter() throws {
        report(snapshot(nil, gateway: "192.168.1.1", settling: true))
        #expect(network.question == nil)
        report(snapshot(nil, gateway: "192.168.1.1"))
        #expect(network.question != nil)
        network.decideLater()
        report(snapshot(nil, gateway: "192.168.1.1", router: "10:00:00:00:00:01"))
        #expect(network.question == nil, "the same stay")
        report(snapshot(nil, gateway: "192.168.1.1", router: "10:00:00:00:00:02"))
        #expect(network.question != nil, "another network")
    }

    @Test("a VPN is remembered only together with the network it was on, and does not end a stay")
    func aVPNIsRememberedOnlyTogetherWithItsNetwork() throws {
        let home = try model.profiles.create(name: "Home")
        var here = snapshot(nil, gateway: "192.168.1.1")
        here.vpns = [VPNConnection(name: "Office", server: "vpn.example")]
        report(here)
        #expect(!network.remembersAnswer, "a VPN does not tell one network from another")
        here.routerHardwareAddress = "10:00:00:00:00:01"
        report(here)
        network.decideLater()
        here.vpns = nil
        report(here)
        #expect(network.question == nil, "the VPN went, the network is the same")
        report(snapshot(nil, satisfied: false), .offline)
        here.vpns = [VPNConnection(name: "Office", server: "vpn.example")]
        report(here)
        try network.turnOn(profileID: home.id)
        let expected = NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01", vpnRemoteHostname: "Office")
        #expect(model.store.profiles.first?.networks == [expected])
        #expect(network.question == nil)
        here.vpns = nil
        report(here)
        #expect(network.question != nil, "what was chosen under the VPN does not hold without it")
    }

    @Test("an old entry by the address alone is asked about once, whatever the setting for unknown networks, and is completed by the answer")
    func anOldEntryIsAskedAboutAndCompleted() throws {
        let old = NetworkMatch(networkFingerprint: "gw:192.168.1.1")
        let (cafe, home) = (try model.profiles.create(name: "Café"), try model.profiles.create(name: "Home", networks: [old]))
        model.store.settings.profiles.unknownNetwork = .deactivate
        report(snapshot(nil, gateway: "10.0.0.7", router: "10:00:00:00:00:07"), .unknownNetworkProfile)
        #expect(network.question == nil, "no entry fits")
        // In a café with the same address the old entry stays, because it may still mean the network at home.
        report(snapshot(nil, gateway: "192.168.1.1", router: "10:00:00:00:00:02"), .unknownNetworkProfile)
        #expect(network.questionText.hasPrefix("You already chose for a network with this router address"))
        try network.turnOn(profileID: cafe.id)
        #expect(network.question == nil)
        func networks(_ id: String) -> [NetworkMatch]? { model.store.profiles.first { $0.id == id }?.networks }
        #expect(networks(home.id) == [old])
        report(snapshot(nil, gateway: "192.168.1.1", router: "10:00:00:00:00:01"), .unknownNetworkProfile)
        #expect(network.question != nil)
        try network.turnOn(profileID: home.id)
        #expect(networks(home.id) == [NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01")])
        report(snapshot(nil, gateway: "192.168.1.1", router: "10:00:00:00:00:03"), .unknownNetworkProfile)
        #expect(network.question == nil, "no old entry is left, so the setting decides")
    }

    @Test("an old answer by the address alone is completed the same way")
    func anOldAnswerIsCompleted() {
        model.store.settings.profiles.rememberedNetworks.remember(.nothing, on: NetworkMatch(networkFingerprint: "gw:192.168.1.1"))
        report(snapshot(nil, gateway: "192.168.1.1", router: "10:00:00:00:00:01"))
        #expect(network.question != nil)
        network.doNothing()
        #expect(network.question == nil)
        #expect(
            model.store.settings.profiles.rememberedNetworks.entries.map(\.network) == [
                NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01")
            ])
    }

    @Test("an entry stored with a hardware address many routers share is asked about at each join, and stays")
    func anEntryWithASharedRouterIsAskedAbout() throws {
        let entry = NetworkMatch(networkFingerprint: "gw:10.0.0.1", routerHardwareAddress: "00:00:0c:9f:f0:01")
        let work = try model.profiles.create(name: "Work", networks: [entry])
        model.store.settings.profiles.unknownNetwork = .deactivate
        report(snapshot(nil, gateway: "10.0.0.2"), .unknownNetworkProfile)
        #expect(network.question == nil, "no entry fits")
        for _ in 1...2 {
            report(snapshot(nil, gateway: "10.0.0.1"), .unknownNetworkProfile)
            #expect(network.question != nil)
            try network.turnOn(profileID: work.id)
            #expect(network.question == nil && model.store.activeProfileID == work.id)
            #expect(model.store.profiles.first?.networks == [entry], "nothing new to know the network by")
            report(snapshot(nil, satisfied: false), .offline)
        }
    }

    @Test("an answer that is refused keeps the question")
    func aRefusedAnswerKeepsTheQuestion() {
        report(snapshot("Library"))
        model.store.settings.security.allowProfileSwitching = false
        #expect(throws: ProfileError.switchingNotAllowed) { try network.turnProfileOff() }
        #expect(network.question != nil)
        #expect(model.store.settings.profiles.rememberedNetworks.entries.isEmpty)
    }

    // MARK: the notification

    @Test("each switch by the network is said once, by the profile's name or as turned off")
    func eachSwitchIsSaidOnce() throws {
        let cafe = try model.profiles.create(name: "Café")
        report(snapshot("Library"), switched: nil)
        #expect(notifier.posted.isEmpty)
        report(snapshot("CafeNet"), .switched, profile: cafe.id, switched: 10)
        #expect(notifier.posted.map(\.kind) == [.profileSwitch])
        #expect(notifier.posted.last?.body == "Profile Café is active.")
        report(snapshot("CafeNet"), .switched, profile: cafe.id, switched: 10)
        report(snapshot("CafeNet"), .unchanged, profile: cafe.id, switched: 10)
        #expect(notifier.posted.count == 1, "the same switch again")
        report(snapshot("Airport"), .unknownNetworkProfile, switched: 20)
        #expect(notifier.posted.count == 2)
        #expect(notifier.posted.last?.body == "The profile was turned off.")
        // An answer that was overtaken by a newer one, then the newer one again.
        report(snapshot("CafeNet"), .switched, profile: cafe.id, switched: 10)
        report(snapshot("Airport"), .unknownNetworkProfile, switched: 20)
        #expect(notifier.posted.count == 2)
    }

    @Test("a switch followed by another network before it was read names the profile that is on")
    func aSwitchFollowedByAnotherNetworkNamesTheProfileThatIsOn() throws {
        let cafe = try model.profiles.create(name: "Café")
        report(snapshot("Library"))
        model.store.activeProfileID = cafe.id
        report(snapshot(nil, satisfied: false), .offline, switched: 10)
        #expect(notifier.posted.map(\.body) == ["Profile Café is active."])
    }

    @Test("nothing is said about the state at launch, a person's own choice, or with the setting off")
    func nothingIsSaidWithoutANewSwitch() throws {
        let cafe = try model.profiles.create(name: "Café")
        report(snapshot("CafeNet"), .switched, profile: cafe.id, switched: 10)
        #expect(notifier.posted.isEmpty, "the first report after the launch")
        try model.profiles.activate(nil)
        report(snapshot("CafeNet"), .switched, profile: cafe.id, switched: 10)
        #expect(notifier.posted.isEmpty, "a person's own choice")
        model.store.settings.notifications.profileSwitching = false
        report(snapshot("Airport"), .unknownNetworkProfile, switched: 20)
        model.store.settings.notifications.profileSwitching = true
        report(snapshot("Airport"), .unknownNetworkProfile, switched: 20)
        #expect(notifier.posted.isEmpty, "a switch that came while the setting was off is not said later")
    }
}

/// Answers and notices where a lock or a changed clock is in the way.
extension NetworkFollowerTests {
    @Test("with rule editing locked, a refused answer does not turn the profile on")
    func aLockedAnswerChangesNothing() throws {
        let home = try model.profiles.create(name: "Home")
        report(snapshot("Library"))
        model.store.settings.security.allowRuleEditing = false
        #expect(throws: StoreError.self) { try network.turnOn(profileID: home.id) }
        #expect(model.store.activeProfileID == nil)
        #expect(network.question != nil)
    }

    @Test("a switch is said although an earlier one carries a later time because the clock was set back")
    func aSwitchIsSaidAfterTheClockWasSetBack() throws {
        let cafe = try model.profiles.create(name: "Café")
        let now = model.store.now.timeIntervalSince(start)
        report(snapshot("Library"), switched: nil)
        // Made while the clock ran a day ahead.
        report(snapshot("Airport"), .unknownNetworkProfile, switched: now + 86_400)
        report(snapshot("Airport"), .unknownNetworkProfile, switched: now + 86_400)
        #expect(notifier.posted.count == 1)
        report(snapshot("CafeNet"), .switched, profile: cafe.id, switched: now - 5)
        #expect(notifier.posted.last?.body == "Profile Café is active.")
        report(snapshot("CafeNet"), .switched, profile: cafe.id, switched: now - 5)
        #expect(notifier.posted.count == 2, "the same switch again")
    }
}
