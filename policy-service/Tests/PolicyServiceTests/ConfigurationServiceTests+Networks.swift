import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// How long a profile picked by hand stands while the Mac changes networks (invariants.md F37), told to the service as network discovery does.
///
/// Home and the café have the same router address and no Wi-Fi name, so only the router's hardware address tells them apart. It is looked for
/// after every join, also after the Mac slept.
extension ConfigurationServiceTests {
    enum Place: String, Sendable {
        case home, cafe, office
        /// The router is still looked for: this may be home, the café or the office.
        case settling
        /// The search is over and found no router.
        case hidden
        /// Another router address, so another network from the first moment.
        case hotelSettling, hotel
        /// Home with a VPN no profile is linked to, and with one that has a profile.
        case homeVPN, homeWorkVPN
        /// A VPN hides which network it runs over, as on a Mac with both Wi-Fi and a cable.
        case tunnel
        /// Only the IPv6 address of the router is known, as right after sleep: home, the café, and one whose router is still looked for.
        case homeV6, cafeV6, settlingV6
        case offline

        var snapshot: NetworkSnapshot {
            let router: String? =
                switch self {
                case .home, .homeVPN, .homeWorkVPN, .homeV6: "10:00:00:00:00:01"
                case .cafe, .cafeV6: "10:00:00:00:00:02"
                case .office: "10:00:00:00:00:03"
                case .hotel: "10:00:00:00:00:04"
                case .settling, .hidden, .hotelSettling, .settlingV6, .tunnel, .offline: nil
                }
            let gateway: String? =
                switch self {
                case .hotel, .hotelSettling: "10.0.0.1"
                case .homeV6, .cafeV6, .settlingV6: "fe80::1"
                case .tunnel: nil
                default: "192.168.1.1"
                }
            let vpn: String? = self == .homeVPN || self == .tunnel ? "other.example" : self == .homeWorkVPN ? "work.example" : nil
            return NetworkSnapshot(
                satisfied: self != .offline, interfaceName: self == .tunnel ? "utun7" : "en0", interfaceKind: self == .tunnel ? .other : .wifi,
                gateway: gateway, routerHardwareAddress: router,
                isSettling: [.settling, .hotelSettling, .settlingV6].contains(self) ? true : nil, vpnRemoteHostname: vpn,
                vpns: vpn.map { [VPNConnection(name: "VPN", server: $0)] }, observedAt: Date(timeIntervalSince1970: 1_000))
        }
    }
    enum Step: Sendable {
        case at(Place)
        /// The person picks the profile "own".
        case pick
    }
    struct Trip: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// What to do in an unknown network; nil when networks choose no profile at all.
        let unknown: String?
        /// Each step with the profile that is active after it.
        let steps: [(Step, String?)]
        init(_ name: String, _ unknown: String?, _ steps: [(Step, String?)]) { (testDescription, self.unknown, self.steps) = (name, unknown, steps) }
    }

    /// An unknown network leaves the profile alone.
    static let leaving: [Trip] = [
        Trip("ask: the same network again", "ask", [(.at(.home), "home"), (.pick, "own"), (.at(.home), "own")]),
        Trip("ask: asleep at home", "ask", [(.at(.home), "home"), (.pick, "own"), (.at(.offline), "own"), (.at(.settling), "own"), (.at(.home), "own")]),
        Trip("ask: in the café", "ask", [(.at(.home), "home"), (.at(.cafe), "home"), (.pick, "own"), (.at(.cafe), "own"), (.at(.home), "home")]),
        Trip(
            "ask: in a café that settles", "ask",
            [(.at(.home), "home"), (.at(.settling), "home"), (.pick, "own"), (.at(.hidden), "own"), (.at(.settling), "own"), (.at(.home), "home")]),
        Trip(
            "ask: in a café without a known router", "ask",
            [(.at(.home), "home"), (.at(.hidden), "home"), (.pick, "own"), (.at(.offline), "own"), (.at(.home), "home")]),
        Trip("ask: at home, then through the café and back", "ask", [(.at(.home), "home"), (.pick, "own"), (.at(.cafe), "own"), (.at(.home), "home")]),
        Trip("nothing: in the café", "nothing", [(.at(.home), "home"), (.at(.cafe), "home"), (.pick, "own"), (.at(.home), "home")])
    ]
    /// An unknown network turns the profile off, also for as long as home is not recognized.
    static let turningOff: [Trip] = [
        Trip("off: home settles", "deactivate", [(.at(.home), "home"), (.at(.settling), nil), (.at(.home), "home")]),
        Trip("off: asleep at home", "deactivate", [(.at(.home), "home"), (.pick, "own"), (.at(.offline), "own"), (.at(.settling), "own"), (.at(.home), "own")]),
        Trip("off: at home, then the café", "deactivate", [(.at(.home), "home"), (.pick, "own"), (.at(.settling), "own"), (.at(.cafe), nil)]),
        Trip(
            "off: at home, then a café without a known router", "deactivate",
            [(.at(.home), "home"), (.pick, "own"), (.at(.settling), "own"), (.at(.hidden), nil)]),
        Trip(
            "off: in a café that settles", "deactivate",
            [(.at(.home), "home"), (.at(.settling), nil), (.pick, "own"), (.at(.cafe), "own"), (.at(.settling), "own"), (.at(.home), "home")]),
        Trip("off: while home settles", "deactivate", [(.at(.home), "home"), (.at(.settling), nil), (.pick, "own"), (.at(.home), "own")]),
        Trip(
            "off: in a network that is left before it is known", "deactivate",
            [(.at(.home), "home"), (.at(.settling), nil), (.pick, "own"), (.at(.offline), "own"), (.at(.home), "home")]),
        Trip("off: another router address", "deactivate", [(.at(.home), "home"), (.pick, "own"), (.at(.hotelSettling), nil)]),
        Trip(
            "off: while the hotel settles", "deactivate",
            [(.at(.home), "home"), (.at(.hotelSettling), nil), (.pick, "own"), (.at(.hotel), "own"), (.at(.home), "home")]),
        Trip("off: the router is found late", "deactivate", [(.at(.hidden), nil), (.pick, "own"), (.at(.hidden), "own"), (.at(.cafe), "own")]),
        Trip(
            "off: a network answered with \"do nothing\"", "deactivate",
            [(.at(.home), "home"), (.at(.settling), nil), (.at(.office), "home"), (.pick, "own"), (.at(.settling), "own"), (.at(.office), "own")])
    ]
    /// An unknown network turns on a profile of its own.
    static let turningOn: [Trip] = [
        Trip("on: home settles", "activate", [(.at(.home), "home"), (.at(.settling), "away"), (.at(.home), "home")]),
        Trip("on: asleep at home", "activate", [(.at(.home), "home"), (.pick, "own"), (.at(.settling), "own"), (.at(.home), "own")]),
        Trip("on: at home, then the café", "activate", [(.at(.home), "home"), (.pick, "own"), (.at(.settling), "own"), (.at(.cafe), "away")]),
        Trip("on: from one unknown network to another", "activate", [(.at(.hotel), "away"), (.pick, "own"), (.at(.cafe), "away")])
    ]
    /// A VPN is no other network, but may have a profile. With switching off, networks choose nothing.
    static let others: [Trip] = [
        Trip("a VPN comes and goes", "deactivate", [(.at(.home), "home"), (.pick, "own"), (.at(.homeVPN), "own"), (.at(.home), "own")]),
        Trip("a VPN with a profile", "ask", [(.at(.home), "home"), (.pick, "own"), (.at(.homeWorkVPN), "work"), (.pick, "own"), (.at(.homeWorkVPN), "own")]),
        Trip("ask: a VPN hides home", "ask", [(.at(.home), "home"), (.pick, "own"), (.at(.tunnel), "own"), (.at(.home), "own")]),
        Trip("ask: chosen while a VPN hides home", "ask", [(.at(.home), "home"), (.at(.tunnel), "home"), (.pick, "own"), (.at(.home), "own")]),
        Trip(
            "ask: from home to the café behind one VPN", "ask",
            [(.at(.home), "home"), (.pick, "own"), (.at(.tunnel), "own"), (.at(.cafe), "own"), (.at(.tunnel), "own"), (.at(.home), "home")]),
        Trip("off: a VPN hides home", "deactivate", [(.at(.home), "home"), (.pick, "own"), (.at(.tunnel), nil), (.at(.home), "home")]),
        Trip("switching is off", nil, [(.at(.home), nil), (.pick, "own"), (.at(.cafe), "own"), (.at(.settling), "own"), (.at(.home), "own")])
    ]

    /// The router of a network is first known by its IPv6 address, then by the one a profile is linked to.
    static let otherAddresses: [Trip] = [
        Trip("ask: home over IPv6 first", "ask", [(.at(.home), "home"), (.pick, "own"), (.at(.homeV6), "own"), (.at(.home), "own")]),
        Trip(
            "ask: asleep at home, IPv6 first", "ask",
            [(.at(.home), "home"), (.pick, "own"), (.at(.offline), "own"), (.at(.settlingV6), "own"), (.at(.homeV6), "own"), (.at(.home), "own")]),
        Trip(
            "off: asleep at home, IPv6 first", "deactivate",
            [(.at(.home), "home"), (.pick, "own"), (.at(.offline), "own"), (.at(.settlingV6), "own"), (.at(.homeV6), "own"), (.at(.home), "own")]),
        Trip("off: home over IPv6 without a choice", "deactivate", [(.at(.home), "home"), (.at(.homeV6), nil), (.at(.home), "home")]),
        Trip(
            "off: chosen while home settles over IPv6", "deactivate",
            [(.at(.home), "home"), (.at(.settlingV6), nil), (.pick, "own"), (.at(.home), "own"), (.at(.settling), "own"), (.at(.cafe), nil)]),
        Trip(
            "ask: through the café over IPv6", "ask", [(.at(.home), "home"), (.pick, "own"), (.at(.cafeV6), "own"), (.at(.home), "home")]),
        Trip("off: the café over IPv6", "deactivate", [(.at(.home), "home"), (.pick, "own"), (.at(.settlingV6), "own"), (.at(.cafeV6), nil)])
    ]

    @Test("a profile picked by hand stands in the network it was picked in", arguments: leaving + turningOff + turningOn + others + otherAddresses)
    func aProfilePickedByHandStandsInItsNetwork(trip: Trip) async throws {
        func linked(_ id: String, _ match: NetworkMatch?, priority: Int = 0) -> Profile {
            Profile(id: id, name: id, priority: priority, networks: match.map { [$0] } ?? [])
        }
        let configuration = Configuration(
            policy: Policy(rules: []),
            profiles: [
                linked("home", NetworkMatch(networkFingerprint: "gw:192.168.1.1", routerHardwareAddress: Place.home.snapshot.routerHardwareAddress)),
                linked("work", NetworkMatch(vpnRemoteHostname: "work.example"), priority: 1), linked("own", nil), linked("away", nil)
            ])
        let office = #"{"network":{"networkFingerprint":"gw:192.168.1.1","routerHardwareAddress":"10:00:00:00:00:03"},"action":"nothing"}"#
        let profiles =
            trip.unknown.map { #""automaticSwitching":true,"unknownNetwork":"\#($0)","unknownNetworkProfileID":"away","rememberedNetworks":[\#(office)]"# }
            ?? #""automaticSwitching":false"#
        let fixture = try await fixture(configuration, savedSettings: #"{"schema":1,"settings":{"profiles":{\#(profiles)}}}"#)
        for (number, (step, expected)) in trip.steps.enumerated() {
            switch step {
            case .at(let place): _ = try await fixture.service.networkChanged(place.snapshot)
            case .pick: _ = try await fixture.service.setActiveProfile("own", as: administrator())
            }
            #expect(await fixture.service.activeProfileState().profileID == expected, "step \(number + 1): \(step)")
        }
    }
}
