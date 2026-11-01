import PortsTestSupport
import TrafficStats
import PolicyCore
import PolicyService
@testable import OpenConnectionKit
import PolicyWire
import CryptoKit
import ProcessIdentityBoundary
import Foundation
import Testing

/// How the alert's choices become a rule: scope, ports, lifetime, profile and approval.
@Suite(.publicSuffixList)
@MainActor struct AlertRuleBuilderTests {
    @Test("the scope choices set the endpoint, the ports and the protocol")
    func scopeChoicesSetTheEndpointPortsAndProtocol() throws {
        let req = sampleRequest()
        func rule(_ scope: AlertScopeKind, _ detail: PortDetail) throws -> Rule {
            var ch = AlertChoice()
            ch.lifetime = .forever
            ch.scope = scope
            ch.portDetail = detail
            return try #require(try AlertRuleBuilder.rule(for: req, action: .allow, choice: ch, activeProfileID: nil, now: Date()))
        }
        let host = try rule(.host, .anyPortAndProtocol)
        #expect(host.destination?.value == "files.example.org")
        #expect(host.ports == nil)
        #expect(host.transport == nil)
        let hostPort = try rule(.host, .specificPortAndProtocol)
        #expect(RuleDraft.formatPorts(hostPort.ports) == "443")
        #expect(hostPort.transport == .tcp)
        let portOnly = try rule(.port, .specificPortAndProtocol)
        #expect(portOnly.destination == nil)
        #expect(RuleDraft.formatPorts(portOnly.ports) == "443")
        let any = try rule(.anyServer, .anyPortAndProtocol)
        #expect(any.destination == nil)
        #expect(any.ports == nil)
        let domain = try rule(.domain, .anyPortAndProtocol)
        #expect(domain.destination?.kind == .domain)
        #expect(domain.destination?.value == "example.org", "wildcarding chooses the registrable domain")
    }

    @Test("subnet wildcarding uses the network of the address")
    func subnetWildcardingUsesTheAddressNetwork() {
        #expect(AlertRuleBuilder.subnet(of: "203.0.113.7") == "203.0.113.0/24")
    }

    @Test("approval follows how the answer was given and the unapproved-by-default setting")
    func approvalFollowsHowTheAnswerWasGivenAndTheSetting() {
        var ch = AlertChoice()
        ch.lifetime = .forever
        #expect(!AlertRuleBuilder.approval(for: ch, automatic: true, markNewRulesUnapproved: false))
        #expect(AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: false))
        #expect(!AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: true), "Forever with the switch on stays unapproved")
        ch.lifetime = .duration(600)
        #expect(AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: true))
    }

    @Test("each lifetime sets its token or deadline and is refused when the request cannot carry it")
    func lifetimesSetTheTokenOrDeadlineAndRefuseWhatTheRequestCannotCarry() throws {
        let req = sampleRequest()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func rule(_ l: LifetimeOption) throws -> Rule? {
            var ch = AlertChoice()
            ch.lifetime = l
            return try AlertRuleBuilder.rule(for: req, action: .allow, choice: ch, activeProfileID: nil, now: now)
        }
        #expect(try rule(.untilQuit)?.lifetime?.kind == .untilProcessExit)
        #expect(try rule(.untilQuit)?.lifetime?.token == "inst-1")
        #expect(try rule(.untilLogout)?.lifetime?.token == "sess-1")
        #expect(try rule(.untilRestart)?.lifetime?.token == "boot-1")
        #expect(try rule(.duration(600))?.lifetime?.deadline == now.addingTimeInterval(600))
        #expect(try rule(.duration(30 * 86_400))?.lifetime?.deadline == now.addingTimeInterval(30 * 86_400))
        #expect(try rule(.once) == nil)
        let noToken = sampleRequest(instance: nil, session: nil, boot: nil)
        #expect(!AlertRuleBuilder.lifetimes(for: noToken).contains(.untilQuit))
        var ch = AlertChoice()
        ch.lifetime = .untilQuit
        #expect(throws: (any Error).self) { try AlertRuleBuilder.rule(for: noToken, action: .allow, choice: ch, activeProfileID: nil, now: now) }
        #expect(throws: (any Error).self) { try AlertRuleBuilder.rule(for: req, action: .ask, choice: ch, activeProfileID: nil, now: now) }
    }

    @Test("limiting a rule to the active profile sets its profile")
    func limitingToTheActiveProfileSetsTheProfile() throws {
        var ch = AlertChoice()
        ch.lifetime = .forever
        ch.onlyInActiveProfile = true
        let r = try AlertRuleBuilder.rule(for: sampleRequest(), action: .allow, choice: ch, activeProfileID: "work", now: Date())
        #expect(r?.profileID == "work")
    }
}
