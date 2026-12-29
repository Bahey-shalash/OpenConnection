import Foundation
import Testing
@testable import PolicyCore

/// Which port a rule's ports are about.
extension PolicyEngineTests {
    @Test("a rule's port is this Mac's for an incoming connection and the server's for an outgoing one")
    func aRulesPortIsTheServersEnd() throws {
        var rule = Rule(id: "ssh", action: .allow)
        rule.ports = [PortRange(22)]
        var engine = try makeEngine([rule])
        var incoming = rowFlow(names: nil)
        incoming.direction = .incoming
        incoming.remotePort = 53_533
        incoming.localPort = 22
        #expect(incoming.servicePort == 22)
        #expect(engine.evaluate(incoming).action == .allow)
        incoming.remotePort = 22
        incoming.localPort = 8_080
        #expect(engine.evaluate(incoming).action == .ask, "the other side's port says nothing about what it reaches")
        incoming.localPort = nil
        #expect(engine.evaluate(incoming).action == .ask, "an unknown port is not the wanted one")
        var outgoing = rowFlow(names: nil)
        outgoing.remotePort = 22
        outgoing.localPort = 53_533
        #expect(outgoing.servicePort == 22)
        #expect(engine.evaluate(outgoing).action == .allow)
    }
}
