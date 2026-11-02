import Foundation

/// A one-question DNS message for `example.test` (class IN, type A): a query, a response, or a truncated response.
func queryPacket(id: UInt16 = 0x1234, response: Bool = false, truncated: Bool = false) -> Data {
    Data([UInt8(id >> 8), UInt8(id & 255), response ? (truncated ? 0x83 : 0x81) : 0x01, response ? 0x80 : 0x00, 0, 1, 0, 0, 0, 0, 0, 0, 7])
        + Data("example".utf8) + Data([4]) + Data("test".utf8) + Data([0, 0, 1, 0, 1])
}
