import Foundation

// HPACK (RFC 7541) header compression: a complete decoder (static and dynamic tables, Huffman strings, size
// updates) and an encoder limited to what a DoH request needs (literals without indexing). Original code; the static
// table and the Huffman code are the constants published in RFC 7541 appendices A and B. The decoder is exercised
// with the RFC's own appendix C vectors in the tests.

enum HPACKError: Error, Equatable {
    case truncated, integerOverflow, invalidIndex, invalidHuffman, invalidTableSizeUpdate, headerListTooLarge, invalidHeaderName
}
struct HPACKHeader: Equatable, Sendable {
    let name: String
    let value: String
}

enum HPACKHuffman {
    /// Code (right-aligned) and length in bits for symbols 0...255 and the end-of-string symbol 256.
    static let codes: [(code: UInt32, bits: UInt8)] = [
        (0x1ff8, 13), (0x7fffd8, 23), (0xfffffe2, 28), (0xfffffe3, 28), (0xfffffe4, 28), (0xfffffe5, 28),
        (
            0xfffffe6,
            28
        ), (0xfffffe7, 28), (0xfffffe8, 28), (0xffffea, 24), (0x3ffffffc, 30), (0xfffffe9, 28), (0xfffffea, 28),
        (0x3ffffffd, 30), (0xfffffeb, 28), (0xfffffec, 28), (0xfffffed, 28), (0xfffffee, 28), (0xfffffef, 28),
        (0xffffff0, 28), (0xffffff1, 28), (0xffffff2, 28), (0x3ffffffe, 30), (0xffffff3, 28), (0xffffff4, 28),
        (0xffffff5, 28), (0xffffff6, 28), (0xffffff7, 28), (0xffffff8, 28), (0xffffff9, 28), (0xffffffa, 28),
        (0xffffffb, 28), (0x14, 6), (0x3f8, 10), (0x3f9, 10), (0xffa, 12), (0x1ff9, 13), (0x15, 6), (0xf8, 8),
        (
            0x7fa,
            11
        ), (0x3fa, 10), (0x3fb, 10), (0xf9, 8), (0x7fb, 11), (0xfa, 8), (0x16, 6), (0x17, 6), (0x18, 6), (0x0, 5),
        (0x1, 5), (0x2, 5), (0x19, 6), (0x1a, 6), (0x1b, 6), (0x1c, 6), (0x1d, 6), (0x1e, 6), (0x1f, 6), (0x5c, 7),
        (0xfb, 8), (0x7ffc, 15), (0x20, 6), (0xffb, 12), (0x3fc, 10), (0x1ffa, 13), (0x21, 6), (0x5d, 7), (0x5e, 7),
        (0x5f, 7), (0x60, 7), (0x61, 7), (0x62, 7), (0x63, 7), (0x64, 7), (0x65, 7), (0x66, 7), (0x67, 7), (0x68, 7),
        (0x69, 7), (0x6a, 7), (0x6b, 7), (0x6c, 7), (0x6d, 7), (0x6e, 7), (0x6f, 7), (0x70, 7), (0x71, 7), (0x72, 7),
        (0xfc, 8), (0x73, 7), (0xfd, 8), (0x1ffb, 13), (0x7fff0, 19), (0x1ffc, 13), (0x3ffc, 14), (0x22, 6),
        (
            0x7ffd,
            15
        ), (0x3, 5), (0x23, 6), (0x4, 5), (0x24, 6), (0x5, 5), (0x25, 6), (0x26, 6), (0x27, 6), (0x6, 5), (0x74, 7),
        (0x75, 7), (0x28, 6), (0x29, 6), (0x2a, 6), (0x7, 5), (0x2b, 6), (0x76, 7), (0x2c, 6), (0x8, 5), (0x9, 5),
        (0x2d, 6), (0x77, 7), (0x78, 7), (0x79, 7), (0x7a, 7), (0x7b, 7), (0x7ffe, 15), (0x7fc, 11), (0x3ffd, 14),
        (0x1ffd, 13), (0xffffffc, 28), (0xfffe6, 20), (0x3fffd2, 22), (0xfffe7, 20), (0xfffe8, 20), (0x3fffd3, 22),
        (0x3fffd4, 22), (0x3fffd5, 22), (0x7fffd9, 23), (0x3fffd6, 22), (0x7fffda, 23), (0x7fffdb, 23),
        (
            0x7fffdc,
            23
        ), (0x7fffdd, 23), (0x7fffde, 23), (0xffffeb, 24), (0x7fffdf, 23), (0xffffec, 24), (0xffffed, 24),
        (0x3fffd7, 22), (0x7fffe0, 23), (0xffffee, 24), (0x7fffe1, 23), (0x7fffe2, 23), (0x7fffe3, 23),
        (
            0x7fffe4,
            23
        ), (0x1fffdc, 21), (0x3fffd8, 22), (0x7fffe5, 23), (0x3fffd9, 22), (0x7fffe6, 23), (0x7fffe7, 23),
        (0xffffef, 24), (0x3fffda, 22), (0x1fffdd, 21), (0xfffe9, 20), (0x3fffdb, 22), (0x3fffdc, 22), (0x7fffe8, 23),
        (0x7fffe9, 23), (0x1fffde, 21), (0x7fffea, 23), (0x3fffdd, 22), (0x3fffde, 22), (0xfffff0, 24),
        (
            0x1fffdf,
            21
        ), (0x3fffdf, 22), (0x7fffeb, 23), (0x7fffec, 23), (0x1fffe0, 21), (0x1fffe1, 21), (0x3fffe0, 22),
        (0x1fffe2, 21), (0x7fffed, 23), (0x3fffe1, 22), (0x7fffee, 23), (0x7fffef, 23), (0xfffea, 20), (0x3fffe2, 22),
        (0x3fffe3, 22), (0x3fffe4, 22), (0x7ffff0, 23), (0x3fffe5, 22), (0x3fffe6, 22), (0x7ffff1, 23),
        (
            0x3ffffe0,
            26
        ), (0x3ffffe1, 26), (0xfffeb, 20), (0x7fff1, 19), (0x3fffe7, 22), (0x7ffff2, 23), (0x3fffe8, 22),
        (0x1ffffec, 25), (0x3ffffe2, 26), (0x3ffffe3, 26), (0x3ffffe4, 26), (0x7ffffde, 27), (0x7ffffdf, 27),
        (0x3ffffe5, 26), (0xfffff1, 24), (0x1ffffed, 25), (0x7fff2, 19), (0x1fffe3, 21), (0x3ffffe6, 26),
        (
            0x7ffffe0,
            27
        ), (0x7ffffe1, 27), (0x3ffffe7, 26), (0x7ffffe2, 27), (0xfffff2, 24), (0x1fffe4, 21), (0x1fffe5, 21),
        (0x3ffffe8, 26), (0x3ffffe9, 26), (0xffffffd, 28), (0x7ffffe3, 27), (0x7ffffe4, 27), (0x7ffffe5, 27),
        (0xfffec, 20), (0xfffff3, 24), (0xfffed, 20), (0x1fffe6, 21), (0x3fffe9, 22), (0x1fffe7, 21), (0x1fffe8, 21),
        (0x7ffff3, 23), (0x3fffea, 22), (0x3fffeb, 22), (0x1ffffee, 25), (0x1ffffef, 25), (0xfffff4, 24),
        (
            0xfffff5,
            24
        ), (0x3ffffea, 26), (0x7ffff4, 23), (0x3ffffeb, 26), (0x7ffffe6, 27), (0x3ffffec, 26), (0x3ffffed, 26),
        (0x7ffffe7, 27), (0x7ffffe8, 27), (0x7ffffe9, 27), (0x7ffffea, 27), (0x7ffffeb, 27), (0xffffffe, 28),
        (0x7ffffec, 27), (0x7ffffed, 27), (0x7ffffee, 27), (0x7ffffef, 27), (0x7fffff0, 27), (0x3ffffee, 26),
        (0x3fffffff, 30)
    ]

    /// Binary decoding tree. Node 0 is the root; a child index of -1 means absent; `symbol` is -1 for inner nodes.
    private struct Node { var zero: Int32 = -1, one: Int32 = -1, symbol: Int16 = -1 }
    private static let tree: [Node] = {
        var nodes = [Node()]
        for (symbol, entry) in codes.enumerated() {
            var current = 0
            for shift in stride(from: Int(entry.bits) - 1, through: 0, by: -1) {
                let bit = (entry.code >> UInt32(shift)) & 1
                var next = bit == 0 ? nodes[current].zero : nodes[current].one
                if next < 0 {
                    nodes.append(Node())
                    next = Int32(nodes.count - 1)
                    if bit == 0 { nodes[current].zero = next } else { nodes[current].one = next }
                }
                current = Int(next)
            }
            nodes[current].symbol = Int16(symbol)
        }
        return nodes
    }()

    static func decode(_ bytes: ArraySlice<UInt8>, maximumLength: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        var node = 0
        var pendingBits = 0
        var pendingAllOnes = true
        for byte in bytes {
            for shift in stride(from: 7, through: 0, by: -1) {
                let bit = (byte >> UInt8(shift)) & 1
                let next = bit == 0 ? tree[node].zero : tree[node].one
                guard next >= 0 else { throw HPACKError.invalidHuffman }
                node = Int(next)
                pendingBits += 1
                pendingAllOnes = pendingAllOnes && bit == 1
                let symbol = tree[node].symbol
                if symbol >= 0 {
                    guard symbol != 256 else { throw HPACKError.invalidHuffman }
                    out.append(UInt8(symbol))
                    guard out.count <= maximumLength else { throw HPACKError.headerListTooLarge }
                    node = 0
                    pendingBits = 0
                    pendingAllOnes = true
                }
            }
        }
        // RFC 7541 section 5.2: padding is at most 7 bits and a prefix of the end-of-string code (all ones).
        guard pendingBits <= 7, pendingAllOnes else { throw HPACKError.invalidHuffman }
        return out
    }

    static func encode(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var accumulator: UInt64 = 0
        var count = 0
        for byte in bytes {
            let entry = codes[Int(byte)]
            accumulator = accumulator << UInt64(entry.bits) | UInt64(entry.code)
            count += Int(entry.bits)
            while count >= 8 {
                out.append(UInt8((accumulator >> UInt64(count - 8)) & 0xff))
                count -= 8
            }
            accumulator &= (UInt64(1) << UInt64(count)) - 1
        }
        if count > 0 { out.append(UInt8(((accumulator << UInt64(8 - count)) | ((UInt64(1) << UInt64(8 - count)) - 1)) & 0xff)) }
        return out
    }
}

struct HPACKDecoder {
    static let staticTable: [(String, String)] = [
        (":authority", ""), (":method", "GET"), (":method", "POST"),
        (":path", "/"), (":path", "/index.html"), (":scheme", "http"),
        (":scheme", "https"), (":status", "200"), (":status", "204"),
        (":status", "206"), (":status", "304"), (":status", "400"),
        (":status", "404"), (":status", "500"), ("accept-charset", ""),
        ("accept-encoding", "gzip, deflate"), ("accept-language", ""), ("accept-ranges", ""),
        ("accept", ""), ("access-control-allow-origin", ""), ("age", ""),
        ("allow", ""), ("authorization", ""), ("cache-control", ""),
        ("content-disposition", ""), ("content-encoding", ""), ("content-language", ""),
        ("content-length", ""), ("content-location", ""), ("content-range", ""),
        ("content-type", ""), ("cookie", ""), ("date", ""),
        ("etag", ""), ("expect", ""), ("expires", ""),
        ("from", ""), ("host", ""), ("if-match", ""),
        ("if-modified-since", ""), ("if-none-match", ""), ("if-range", ""),
        ("if-unmodified-since", ""), ("last-modified", ""), ("link", ""),
        ("location", ""), ("max-forwards", ""), ("proxy-authenticate", ""),
        ("proxy-authorization", ""), ("range", ""), ("referer", ""),
        ("refresh", ""), ("retry-after", ""), ("server", ""),
        ("set-cookie", ""), ("strict-transport-security", ""), ("transfer-encoding", ""),
        ("user-agent", ""), ("vary", ""), ("via", ""),
        ("www-authenticate", "")
    ]

    /// Largest dynamic table size this decoder will accept from the peer (our SETTINGS_HEADER_TABLE_SIZE).
    let maximumTableSize: Int
    /// Upper bound for one decoded header list (RFC 7540 counts name + value + 32 bytes per field).
    let maximumHeaderListSize: Int
    private var tableLimit: Int
    private var tableSize = 0
    private var dynamic: [(name: String, value: String)] = []

    init(maximumTableSize: Int = 4096, maximumHeaderListSize: Int = 16_384) {
        self.maximumTableSize = maximumTableSize
        self.maximumHeaderListSize = maximumHeaderListSize
        tableLimit = maximumTableSize
    }

    var dynamicTableSize: Int { tableSize }
    var dynamicEntryCount: Int { dynamic.count }

    static func integer(_ bytes: [UInt8], _ index: inout Int, prefix: Int) throws -> Int {
        guard index < bytes.count else { throw HPACKError.truncated }
        let mask = (1 << prefix) - 1
        var value = Int(bytes[index]) & mask
        index += 1
        guard value == mask else { return value }
        var shift = 0
        while true {
            guard index < bytes.count else { throw HPACKError.truncated }
            let byte = bytes[index]
            index += 1
            guard shift <= 28 else { throw HPACKError.integerOverflow }
            value += Int(byte & 0x7f) << shift
            guard value <= Int(Int32.max) else { throw HPACKError.integerOverflow }
            shift += 7
            if byte & 0x80 == 0 { return value }
        }
    }

    private func string(_ bytes: [UInt8], _ index: inout Int) throws -> String {
        guard index < bytes.count else { throw HPACKError.truncated }
        let huffman = bytes[index] & 0x80 != 0
        let length = try Self.integer(bytes, &index, prefix: 7)
        guard length <= bytes.count - index else { throw HPACKError.truncated }
        guard length <= maximumHeaderListSize else { throw HPACKError.headerListTooLarge }
        let slice = bytes[index..<(index + length)]
        index += length
        let raw = huffman ? try HPACKHuffman.decode(slice, maximumLength: maximumHeaderListSize) : Array(slice)
        return String(decoding: raw, as: UTF8.self)
    }

    private func entry(at index: Int) throws -> (name: String, value: String) {
        guard index >= 1 else { throw HPACKError.invalidIndex }
        if index <= Self.staticTable.count {
            let pair = Self.staticTable[index - 1]
            return (pair.0, pair.1)
        }
        let position = index - Self.staticTable.count - 1
        guard position < dynamic.count else { throw HPACKError.invalidIndex }
        return dynamic[position]
    }

    private mutating func insert(_ name: String, _ value: String) {
        let size = name.utf8.count + value.utf8.count + 32
        while tableSize + size > tableLimit, let last = dynamic.popLast() { tableSize -= last.name.utf8.count + last.value.utf8.count + 32 }
        // An entry larger than the whole table empties the table and is not added (RFC 7541 section 4.4).
        guard size <= tableLimit else { return }
        dynamic.insert((name, value), at: 0)
        tableSize += size
    }
    private mutating func shrink(to limit: Int) {
        tableLimit = limit
        while tableSize > tableLimit, let last = dynamic.popLast() { tableSize -= last.name.utf8.count + last.value.utf8.count + 32 }
    }

    mutating func decode(_ block: [UInt8]) throws -> [HPACKHeader] {
        var headers: [HPACKHeader] = []
        var listSize = 0
        var index = 0
        var sawField = false
        while index < block.count {
            let first = block[index]
            var header: HPACKHeader?
            if first & 0x80 != 0 {
                let pair = try entry(at: try Self.integer(block, &index, prefix: 7))
                header = HPACKHeader(name: pair.name, value: pair.value)
            } else if first & 0xe0 == 0x20 {
                // Dynamic table size update: only permitted before the first field of a block.
                guard !sawField else { throw HPACKError.invalidTableSizeUpdate }
                let size = try Self.integer(block, &index, prefix: 5)
                guard size <= maximumTableSize else { throw HPACKError.invalidTableSizeUpdate }
                shrink(to: size)
            } else {
                let indexing = first & 0xc0 == 0x40
                let prefix = indexing ? 6 : 4
                let nameIndex = try Self.integer(block, &index, prefix: prefix)
                let name = nameIndex == 0 ? try string(block, &index) : try entry(at: nameIndex).name
                let value = try string(block, &index)
                if indexing { insert(name, value) }
                header = HPACKHeader(name: name, value: value)
            }
            if let header {
                sawField = true
                guard !header.name.isEmpty, !header.name.utf8.contains(where: { (65...90).contains($0) }) else { throw HPACKError.invalidHeaderName }
                listSize += header.name.utf8.count + header.value.utf8.count + 32
                guard listSize <= maximumHeaderListSize else { throw HPACKError.headerListTooLarge }
                headers.append(header)
            }
        }
        return headers
    }
}

/// Request-side encoding. Only literals without indexing are emitted, so no encoder state exists and the peer's
/// dynamic table is never touched.
enum HPACKEncoder {
    static func integer(_ value: Int, prefix: Int, flags: UInt8) -> [UInt8] {
        let mask = (1 << prefix) - 1
        guard value >= mask else { return [flags | UInt8(value)] }
        var out = [flags | UInt8(mask)]
        var rest = value - mask
        while rest >= 128 {
            out.append(UInt8(rest & 0x7f) | 0x80)
            rest >>= 7
        }
        out.append(UInt8(rest))
        return out
    }
    static func string(_ value: String) -> [UInt8] {
        let bytes = Array(value.utf8)
        return integer(bytes.count, prefix: 7, flags: 0) + bytes
    }
    /// Indexed field (RFC 7541 section 6.1).
    static func indexed(_ index: Int) -> [UInt8] { integer(index, prefix: 7, flags: 0x80) }
    /// Literal without indexing, name taken from the static table.
    static func literal(nameIndex: Int, value: String) -> [UInt8] { integer(nameIndex, prefix: 4, flags: 0) + string(value) }
    /// Literal without indexing with a literal name.
    static func literal(name: String, value: String) -> [UInt8] { [0] + string(name) + string(value) }
}
