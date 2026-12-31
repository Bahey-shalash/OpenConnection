import PolicyCore

extension RuleDraft {
    /// A number that says something else than the chosen protocol. The rule engine refuses both together.
    var protocolProblem: String? {
        guard let transport, let number = UInt32(customProtocolNumber) else { return nil }
        let named: [(transport: Transport, number: UInt32, name: String)] = [(.tcp, 6, "TCP"), (.udp, 17, "UDP"), (.icmp, 1, "ICMP")]
        if transport == .other, let other = named.first(where: { $0.number == number }) {
            return tr("Number %lld is %@. Choose that as the protocol.", Int(number), other.name)
        }
        guard let chosen = named.first(where: { $0.transport == transport }), chosen.number != number else { return nil }
        return tr("This number is not the one of %@. Clear it, or choose Any as the protocol.", chosen.name)
    }
}
