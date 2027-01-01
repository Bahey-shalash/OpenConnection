import Darwin
import Foundation
import Testing

@testable import DaemonHost

/// The kernel's neighbour table from hand-made buffers, whole and damaged.
struct NeighbourTableTests {
    private let mac: [UInt8] = [0x10, 0x22, 0x33, 0x44, 0x55, 0x66]
    private let router = NumericAddress("192.168.1.1")!

    /// One entry as the kernel writes it: header, neighbour, link-layer address with the interface's name before it.
    private func entry(
        _ address: [UInt8] = [192, 168, 1, 1], mac: [UInt8], interface: UInt16 = 4, name: String = "", flags: Int32 = RTF_LLINFO, version: UInt8 = 5,
        addresses: Int32 = RTA_DST | RTA_GATEWAY
    ) -> [UInt8] {
        let neighbour: [UInt8] =
            address.count == 4
            ? [16, UInt8(AF_INET), 0, 0] + address + [UInt8](repeating: 0, count: 8)
            : [28, UInt8(AF_INET6)] + [UInt8](repeating: 0, count: 6) + address + [0, 0, 0, 0]
        var link: [UInt8] = [0, UInt8(AF_LINK), UInt8(interface), 0, 6, UInt8(name.utf8.count), UInt8(mac.count), 0] + name.utf8 + mac
        link += [UInt8](repeating: 0, count: max(0, 20 - link.count))
        link[0] = UInt8(link.count)
        link += [UInt8](repeating: 0, count: (4 - link.count % 4) % 4)
        var header = rt_msghdr()
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + neighbour.count + link.count)
        header.rtm_version = version
        header.rtm_index = interface
        header.rtm_flags = flags
        header.rtm_addrs = addresses
        return withUnsafeBytes(of: header) { Array($0) } + neighbour + link
    }
    private func read(_ table: [UInt8], _ router: NumericAddress? = nil, interface: UInt32 = 4) -> String? {
        NeighbourTable.hardwareAddress(of: router ?? self.router, interfaceIndex: interface, in: table)?.text
    }

    @Test("the router is found among its neighbours, on its interface")
    func theRouterIsFoundOnItsInterface() {
        let table =
            entry([192, 168, 1, 7], mac: [0x10, 0, 0, 0, 0, 7]) + entry(mac: [0x10, 0, 0, 0, 0, 9], interface: 5)
            + entry(mac: mac, name: "en0") + entry([192, 168, 1, 8], mac: [0x10, 0, 0, 0, 0, 8])
        #expect(read(table) == "10:22:33:44:55:66")
        #expect(read(table, interface: 5) == "10:00:00:00:00:09")
        #expect(read(table, interface: 6) == nil)
        #expect(read(table, interface: 0) == nil, "two interfaces, two routers, no answer")
        #expect(read(table, NumericAddress("192.168.1.9")) == nil)
        #expect(read([]) == nil)
    }

    @Test("an IPv6 router is found by its link-local address, in which the kernel hides the interface")
    func anIPv6RouterIsFound() throws {
        let routerSix = try #require(NumericAddress("fe80::1%en0"))
        let stored: [UInt8] = [0xfe, 0x80, 0, 4] + [UInt8](repeating: 0, count: 11) + [1]
        #expect(read(entry(stored, mac: mac), routerSix) == "10:22:33:44:55:66")
        let global = try #require(NumericAddress("2001:db8::1"))
        #expect(read(entry([0x20, 1, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1], mac: mac), global) == "10:22:33:44:55:66")
        #expect(read(entry(stored, mac: mac)) == nil, "another family")
    }

    @Test("an entry without an answer, a failed one and another kind of route count for nothing, and two answers are none")
    func incompleteEntriesCountForNothing() {
        #expect(read(entry(mac: [])) == nil)
        #expect(read(entry(mac: mac, flags: RTF_LLINFO | RTF_REJECT)) == nil)
        #expect(read(entry(mac: mac, flags: 0)) == nil)
        #expect(read(entry(mac: mac, addresses: RTA_DST)) == nil)
        #expect(read(entry(mac: mac, version: 9)) == nil)
        #expect(read(entry(mac: mac) + entry(mac: mac)) == "10:22:33:44:55:66")
        #expect(read(entry(mac: mac) + entry(mac: [0x10, 0, 0, 0, 0, 9])) == nil)
    }

    @Test("an address many routers share is none")
    func sharedAddressesAreNone() {
        for bytes: [UInt8] in [
            [0, 0, 0, 0, 0, 0], [0xff, 0xff, 0xff, 0xff, 0xff, 0xff], [2, 0, 0, 0, 0, 0],
            [0, 0, 0x5e, 0, 1, 7], [0, 0, 0x5e, 0, 2, 7], [0, 0, 0x0c, 7, 0xac, 1],
            // The newer HSRP (IPv4 and IPv6) and GLBP, which number their routers the same way everywhere.
            [0, 0, 0x0c, 0x9f, 0xf0, 1], [0, 0, 0x0c, 0x9f, 0xff, 0xff], [0, 5, 0x73, 0xa0, 0, 1], [0, 7, 0xb4, 0, 1, 1]
        ] {
            #expect(read(entry(mac: bytes)) == nil, "\(bytes)")
        }
        #expect(HardwareAddress(text: "00:00:0c:9f:00:01") != nil, "outside the range HSRP uses")
        #expect(HardwareAddress(text: "0:1c:42:a:b:c")?.text == "00:1c:42:0a:0b:0c")
        for text in ["", "0:1c:42:a:b", "0:1c:42:a:b:c:d", "0:1c:42:a:b:xyz", "0:1c:42:a::c"] { #expect(HardwareAddress(text: text) == nil, "\(text)") }
    }

    /// Whatever the lengths say, the reading stays inside the buffer (Swift stops the test otherwise) and invents nothing.
    @Test("a buffer cut anywhere, or with any one byte wrong, is read safely")
    func damagedBuffersAreReadSafely() {
        let whole = entry([192, 168, 1, 7], mac: [0x10, 0, 0, 0, 0, 7]) + entry(mac: mac, name: "en0")
        for length in 0..<whole.count { #expect(read(Array(whole.prefix(length))) == nil) }
        for index in whole.indices {
            for value: UInt8 in [0, 1, 0x7f, 0xff] {
                var damaged = whole
                damaged[index] = value
                _ = read(damaged)
            }
        }
        var endless = whole
        (endless[0], endless[1]) = (0, 0)
        #expect(read(endless) == nil, "a length of zero ends the reading")
    }
}
