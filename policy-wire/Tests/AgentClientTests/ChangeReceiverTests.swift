import Testing
import Foundation
@testable import AgentClient
import PolicyWire
import SharedTestSupport

/// The client never depends on the push, and `ChangeReceiver` ignores a push that is larger than the service ever sends.
struct ChangeReceiverTests {
    private func padded(_ json: String, to size: Int) -> Data {
        var data = Data(json.utf8)
        data.append(Data(repeating: UInt8(ascii: " "), count: max(0, size - data.count)))
        return data
    }

    /// Pins invariants.md X30: a change notification over 64 KiB is ignored and one at the limit is delivered.
    @Test("a change notification over 64 KiB is ignored, and one at the limit is delivered")
    func changeNotificationOver64KiBIsIgnored() {
        let receiver = ChangeReceiver()
        let counter = LockedList<Int>()
        receiver.setHandler { note in counter.add(Int(note.sequence)) }
        let json = "{\"sequence\":5,\"kinds\":[\"configuration\"]}"
        receiver.serviceDidChange(payload: padded(json, to: 64 * 1024 + 1))
        #expect(counter.values == [], "one byte over the limit")
        receiver.serviceDidChange(payload: padded(json, to: 64 * 1024))
        #expect(counter.values == [5], "exactly 64 KiB is accepted")
        receiver.serviceDidChange(payload: Data("not json".utf8))
        #expect(counter.values == [5], "a payload that does not decode is ignored too")
    }

    /// Pins invariants.md X30: a DNS push over 2 MiB is ignored and one at the limit is delivered.
    @Test("a DNS push over 2 MiB is ignored, and one at the limit is delivered")
    func dnsPushOver2MiBIsIgnored() {
        let receiver = ChangeReceiver()
        let counter = LockedList<Int>()
        receiver.setDNSHandler { push in counter.add(Int(push.lastLogSequence)) }
        let json = "{\"sequence\":1,\"entries\":[],\"previousLogSequence\":4,\"lastLogSequence\":6}"
        receiver.dnsDidUpdate(payload: padded(json, to: 2 * 1024 * 1024 + 1))
        #expect(counter.values == [])
        receiver.dnsDidUpdate(payload: padded(json, to: 2 * 1024 * 1024))
        #expect(counter.values == [6])
    }

    @Test("damaged pushes are ignored or delivered, and never crash the client")
    func damagedPushes() {
        let receiver = ChangeReceiver(log: ServiceLog())
        let counter = LockedList<UInt64>()
        receiver.setHandler { counter.add($0.sequence) }
        receiver.setDNSHandler { counter.add($0.lastLogSequence) }
        let note = Data(#"{"kinds":["configuration","dns"],"sequence":5}"#.utf8)
        let push = Data(
            (#"{"sequence":1,"entries":[{"sequence":7,"time":"2027-01-15T08:00:00Z","name":"example.com","queryType":"A","outcome":"answered","#
                + #""resolverRole":"primary","channel":"udp","route":"base","usedSecondary":false,"latencyMilliseconds":12.5}],"#
                + #""previousLogSequence":4,"lastLogSequence":6}"#).utf8)
        for (round, var input) in DamagedInput.inputs(2_000).enumerated() {
            let sample = round % 2 == 0 ? note : push
            let payload = round % 3 == 0 ? input.make(from: [sample], garbage: false) : input.message(from: sample)
            if round % 2 == 0 { receiver.serviceDidChange(payload: payload) } else { receiver.dnsDidUpdate(payload: payload) }
        }
        #expect(counter.values.count > 200)
    }

    /// A dropped change leaves the app showing old rules, so the log has to say that it happened.
    @Test("a push that does not decode is logged")
    func anUnreadablePushIsLogged() {
        let lines = LockedList<String>()
        let log = ServiceLog()
        log.setSink { _, _, text, _ in lines.add(text) }
        let receiver = ChangeReceiver(log: log)
        receiver.serviceDidChange(payload: Data("{".utf8))
        receiver.dnsDidUpdate(payload: Data("{".utf8))
        #expect(lines.values.map { $0.contains("(1 bytes)") } == [true, true])
    }
}

private final class LockedList<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Element] = []
    func add(_ value: Element) {
        lock.lock()
        stored.append(value)
        lock.unlock()
    }
    var values: [Element] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
