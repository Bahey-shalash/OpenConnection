import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// The order of what may choose the profile: by hand, the Focus, the network, the start. Nothing is put back; what is left counts.
struct ProfileInputsTests {
    private let me: UInt32 = 501
    private let other: UInt32 = 502
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func network(_ ssid: String, vpn: String? = nil, minute: Double = 0) -> NetworkSnapshot {
        NetworkSnapshot(
            satisfied: true, interfaceName: "en0", interfaceKind: .wifi, ssid: ssid, vpnRemoteHostname: vpn, observedAt: start.addingTimeInterval(minute * 60))
    }
    private func focus(_ profileID: String?, at time: Double, of user: UInt32 = 501, holds: Bool = false) -> ProfileInputs.PersonFocus {
        ProfileInputs.PersonFocus(
            userID: user, choice: FocusChoice(profileID: profileID, holdsQuestions: holds), changedAt: time, isAdministrator: user == 501)
    }

    @Test("a choice by hand goes before the Focus, the Focus before the network, the network before the start")
    func theOrder() {
        var inputs = ProfileInputs(startup: "start")
        #expect(inputs.effective(for: me).profileID == "start")
        inputs.decide("home", for: network("Home"), isNew: false)
        #expect(inputs.effective(for: me) == ("home", .automatic))
        let taken1 = inputs.take(focus("work", at: 1), now: 100)
        #expect(taken1)
        #expect(inputs.effective(for: me) == ("work", .focus))
        inputs.choose("travel")
        #expect(inputs.effective(for: me) == ("travel", .manual))
        let taken2 = inputs.take(focus("reading", at: 2), now: 100)
        #expect(taken2, "a Focus that changes meanwhile is remembered")
        #expect(inputs.effective(for: me) == ("travel", .manual), "and waits behind the choice by hand")
        inputs.release()
        #expect(inputs.effective(for: me) == ("reading", .focus))
        let taken3 = inputs.take(focus(nil, at: 3), now: 100)
        #expect(taken3)
        #expect(inputs.effective(for: me) == ("home", .automatic))
    }

    /// The scope's own example: home, Work Focus, a public network, a VPN, Do Not Disturb, and the Focus off while still away.
    @Test("when a Focus ends only what it asked for goes, and the network of now counts")
    func theFocusEndsSomewhereElse() {
        var inputs = ProfileInputs(startup: nil)
        inputs.decide("home", for: network("Home"), isNew: false)
        _ = inputs.take(focus("work", at: 1), now: 100)
        inputs.decide("public", for: network("Airport"), isNew: false)
        inputs.decide("vpn", for: network("Airport", vpn: "vpn.example.com"), isNew: false)
        #expect(inputs.effective(for: me).profileID == "work")
        _ = inputs.take(focus("work", at: 2, holds: true), now: 100)
        #expect(inputs.questionHolders == [me: true])
        _ = inputs.take(focus(nil, at: 3), now: 100)
        #expect(inputs.questionHolders.isEmpty)
        #expect(inputs.effective(for: me).profileID == "vpn", "not the profile from before the Focus")
    }

    @Test("macOS's own services follow the Focus of someone who is logged in, and who is saved nowhere")
    func onlyALoggedInPersonsFocusCountsForTheMac() throws {
        var inputs = ProfileInputs(startup: "start")
        _ = inputs.take(focus("work", at: 1, holds: true), now: 100)
        _ = inputs.take(focus("reading", at: 2, of: other, holds: true), now: 100)
        #expect(inputs.forTheMac.profileID == "reading", "macOS has not said who is there")
        inputs.loggedIn = [me, other]
        #expect(inputs.forTheMac.profileID == "reading", "also behind a fast user switch")
        #expect(inputs.questionHolders == [me: true, other: false])
        inputs.loggedIn = [me]
        #expect(inputs.forTheMac.profileID == "work", "the last of those who are there")
        inputs.loggedIn = []
        #expect(inputs.forTheMac.profileID == "start")
        #expect(inputs.questionHolders == [me: false, other: false])
        #expect(inputs.effective(for: me).profileID == "work", "their own programs still follow it")
        let saved = try WireCoding.decoder.decode(ProfileInputs.self, from: WireCoding.encoder.encode(inputs))
        #expect(saved.loggedIn == nil)
        inputs.loggedIn = nil
        #expect(saved == inputs)
    }

    @Test("a choice by hand ends with the network's next decision and not with the same one again")
    func aChoiceByHandEnds() {
        var inputs = ProfileInputs(startup: nil)
        inputs.decide("home", for: network("Home"), isNew: false)
        inputs.choose("work")
        inputs.decide("home", for: network("Home", minute: 5), isNew: false)
        #expect(inputs.effective(for: me).profileID == "work", "the same network after a pause")
        inputs.decide("home", for: network("Home 5 GHz"), isNew: false)
        #expect(inputs.effective(for: me).profileID == "home", "another network")
        inputs.choose("work")
        inputs.decide("home", for: network("Home 5 GHz"), isNew: true)
        #expect(inputs.effective(for: me).profileID == "home", "the person changed how networks choose")
        inputs.choose("work")
        inputs.decide(nil, for: network("Home 5 GHz"), isNew: false)
        #expect(inputs.effective(for: me).profileID == nil, "the network now decides something else")
    }

    /// Home and the café share the router's address, and Wi-Fi names are not told: only the router's hardware address tells them apart.
    private func joined(router: String?, isSettling: Bool? = nil, vpn: String? = nil) -> NetworkSnapshot {
        NetworkSnapshot(
            satisfied: true, interfaceName: "en0", interfaceKind: .wifi, gateway: "192.168.1.1", routerHardwareAddress: router, isSettling: isSettling,
            vpnRemoteHostname: vpn, vpns: vpn.map { [VPNConnection(name: "Office", server: $0)] }, observedAt: start)
    }
    private let homeRouter = "10:00:00:00:00:01"

    @Test("a choice by hand stays when the router of the same network is identified a moment later")
    func aChoiceByHandOutlastsSettling() {
        for found in [homeRouter, nil] {
            var inputs = ProfileInputs(startup: nil)
            inputs.decide("home", for: joined(router: nil, isSettling: true), isNew: false)
            inputs.choose("work")
            inputs.decide("home", for: joined(router: found), isNew: false)
            #expect(inputs.effective(for: me).profileID == "work", "router \(found ?? "never found")")
        }
        var inputs = ProfileInputs(startup: nil)
        inputs.decide("home", for: joined(router: homeRouter), isNew: false)
        inputs.choose("work")
        inputs.decide("home", for: joined(router: nil, isSettling: true), isNew: false)
        inputs.decide("home", for: joined(router: homeRouter), isNew: false)
        #expect(inputs.effective(for: me).profileID == "work", "the same network after a pause")
        inputs.decide("home", for: joined(router: "10:00:00:00:00:02"), isNew: false)
        #expect(inputs.effective(for: me).profileID == "home", "another router with the same address is another network")
    }

    @Test("a choice by hand ends in a network whose router is another one or stays unknown")
    func aChoiceByHandEndsInTheCafe() {
        for found in ["10:00:00:00:00:02", nil] {
            var inputs = ProfileInputs(startup: nil)
            inputs.decide("home", for: joined(router: homeRouter), isNew: false)
            inputs.choose("permissive")
            inputs.decide("home", for: joined(router: nil, isSettling: true), isNew: false)
            inputs.decide("home", for: joined(router: found), isNew: false)
            #expect(inputs.effective(for: me).profileID == "home", "router \(found ?? "never found")")
        }
        for found in ["10:00:00:00:00:02", nil] {
            var inputs = ProfileInputs(startup: nil)
            inputs.decide("home", for: joined(router: homeRouter), isNew: false)
            inputs.decide("home", for: joined(router: nil, isSettling: true), isNew: false)
            inputs.choose("work")
            inputs.decide("home", for: joined(router: found), isNew: false)
            #expect(inputs.effective(for: me).profileID == "work", "chosen in the café itself, router \(found ?? "never found")")
        }
    }

    @Test("a VPN that comes or goes ends a choice by hand only when the network then decides something else")
    func aVPNDoesNotEndAChoiceByHand() {
        var inputs = ProfileInputs(startup: nil)
        inputs.decide("home", for: joined(router: homeRouter), isNew: false)
        inputs.choose("work")
        inputs.decide("home", for: joined(router: homeRouter, vpn: "vpn.example.com"), isNew: false)
        #expect(inputs.effective(for: me).profileID == "work")
        inputs.decide("home", for: joined(router: homeRouter), isNew: false)
        #expect(inputs.effective(for: me).profileID == "work")
        inputs.decide("vpn", for: joined(router: homeRouter, vpn: "vpn.example.com"), isNew: false)
        #expect(inputs.effective(for: me).profileID == "vpn")
    }

    @Test("no profile by hand holds against a Focus only when there was something to hold against")
    func noProfileByHand() {
        var inputs = ProfileInputs(startup: nil)
        inputs.choose("work")
        inputs.choose(nil)
        #expect(inputs.byHand == nil)
        _ = inputs.take(focus("work", at: 1), now: 100)
        #expect(inputs.effective(for: me).profileID == "work", "turning a profile off last month does not keep this Focus out")
        inputs.choose(nil)
        #expect(inputs.effective(for: me) == (nil, .manual), "turning off what the Focus brought does")
    }

    @Test("the same change twice and an old one arriving late are not taken")
    func duplicateAndLateChanges() {
        var inputs = ProfileInputs(startup: nil)
        let taken4 = inputs.take(focus("work", at: 10), now: 100)
        #expect(taken4)
        let taken = inputs
        let taken5 = inputs.take(focus("work", at: 10), now: 100)
        #expect(!taken5)
        let taken6 = inputs.take(focus("home", at: 9), now: 100)
        #expect(!taken6)
        #expect(inputs == taken)
        let taken7 = inputs.take(focus(nil, at: 20), now: 100)
        #expect(taken7, "the end of the Focus")
        let taken8 = inputs.take(focus("work", at: 15), now: 100)
        #expect(!taken8, "its start, arriving after its end")
        #expect(inputs.effective(for: me).profileID == nil)
        let taken9 = inputs.take(focus("work", at: 21, of: other), now: 100)
        #expect(taken9, "times are compared for one person only")
    }

    @Test("a clock that was set back does not keep the next change out")
    func aClockSetBack() {
        var inputs = ProfileInputs(startup: nil)
        _ = inputs.take(focus("work", at: 5_000), now: 5_000)
        let taken10 = inputs.take(focus(nil, at: 50), now: 50)
        #expect(taken10)
        #expect(inputs.effective(for: me).profileID == nil)
    }

    @Test("a Focus is its person's alone, and macOS's own services follow the last one")
    func otherPeople() {
        var inputs = ProfileInputs(startup: nil)
        inputs.decide("home", for: network("Home"), isNew: false)
        _ = inputs.take(focus("work", at: 1), now: 100)
        #expect(inputs.effective(for: other).profileID == "home")
        #expect(inputs.effective(for: 0).profileID == "work")
        let assignment = inputs.assignment
        #expect(assignment.profile(for: me) == "work")
        #expect(assignment.profile(for: other) == "home")
        #expect(assignment.profile(for: 65) == "work")
        #expect(assignment.profile(for: nil) == "work")
        #expect(!assignment.isUniform)
        _ = inputs.take(focus("reading", at: 2, of: other), now: 100)
        #expect(inputs.effective(for: me).profileID == "work")
        #expect(inputs.effective(for: 0).profileID == "reading")
        inputs.choose("home")
        #expect(inputs.assignment.isUniform, "a choice by hand is for the whole Mac")
    }

    @Test("a deleted profile is no choice of anybody any more")
    func deletedProfiles() {
        var inputs = ProfileInputs(startup: "start")
        inputs.decide("home", for: network("Home"), isNew: false)
        _ = inputs.take(focus("work", at: 1, holds: true), now: 100)
        inputs.choose("travel")
        inputs.keep(only: [Profile(id: "work", name: "Work"), Profile(id: "home", name: "Home")])
        #expect(inputs.effective(for: me).profileID == "work")
        inputs.keep(only: [Profile(id: "home", name: "Home")])
        #expect(inputs.effective(for: me).profileID == "home")
        #expect(inputs.questionHolders == [me: true], "the rest of the Focus stays")
        inputs.keep(only: [])
        #expect(inputs.effective(for: me).profileID == nil)
    }

    @Test("a state file from before keeps what was chosen, as what it was", arguments: [ActiveProfileSource.manual, .automatic, .startup, .restored])
    func migration(source: ActiveProfileSource) {
        var inputs = ProfileInputs(migrating: ServiceState(activeProfileID: "work", source: source))
        #expect(inputs.effective(for: me).profileID == "work")
        #expect((inputs.byHand != nil) == (source == .manual))
        #expect((inputs.network != nil) == (source == .automatic))
        _ = inputs.take(focus("reading", at: 1), now: 100)
        #expect(inputs.effective(for: me).profileID == (source == .manual ? "work" : "reading"))
    }
}
