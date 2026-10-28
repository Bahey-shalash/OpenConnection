import Foundation
import CryptoKit

struct SaveMark: Equatable {
    var revision: UInt64
    var watermark: Date
    var path: String
    var key: SHA256.Digest
}

private struct HistoryEnvelope: Codable {
    let format: String
    let version: Int
    let revision: UInt64
    let sealed: Data
    var authenticated: Data { Data("\(format)\0\(version)\0\(revision)".utf8) }
}

extension ConnectionHistoryStore {
    /// Ciphertext only. The caller supplies a 256-bit key from its trusted key-management boundary.
    /// Hidden descriptors and flow IDs have already been removed from current state before encoding.
    public func encryptedArchive(using key: SymmetricKey) throws -> Data {
        guard key.bitCount == 256 else { throw HistoryError.invalidInput("History requires a 256-bit key") }
        try Self.validateState(state)
        // One pool for the whole pass: Foundation's encoder and Data(contentsOf:) leave autoreleased objects behind, and this runs every
        // checkpoint on a thread that does not drain per call.
        return try autoreleasepool { try Self.seal(state, using: key) }
    }

    private static func seal(_ state: HistoryState, using key: SymmetricKey) throws -> Data {
        let metadata = HistoryEnvelope(format: "OpenConnection.History", version: 1, revision: state.revision, sealed: Data())
        var combined: Data
        do {
            // Plaintext and its tree-shaped encoder state are gone before the envelope is built.
            let plaintext = try encodePlaintext(state)
            let box = try AES.GCM.seal(plaintext, using: key, authenticating: metadata.authenticated)
            guard let sealed = box.combined else { throw HistoryError.archiveInvalid }
            combined = sealed
        }
        // {"format":...,"revision":...,"sealed":"<base64>","version":1}: what `JSONEncoder` with `.sortedKeys` writes for `HistoryEnvelope`,
        // with the base64 appended in slices instead of going through a String of its own.
        let head = try Self.encoder.encode(metadata.format)
        let tail = try Self.encoder.encode(metadata.version)
        var output = Data()
        output.reserveCapacity(combined.count / 3 * 4 + 128)
        output.append(Data("{\"format\":".utf8))
        output.append(head)
        output.append(Data(",\"revision\":\(metadata.revision),\"sealed\":\"".utf8))
        var offset = combined.startIndex
        while offset < combined.endIndex {
            let end = min(combined.endIndex, offset + 3 * 1_048_576)
            output.append(combined[offset..<end].base64EncodedData())
            offset = end
        }
        combined = Data()
        output.append(Data("\",\"version\":".utf8))
        output.append(tail)
        output.append(UInt8(ascii: "}"))
        guard output.count <= 128 * 1024 * 1024 else { throw HistoryError.capacityExceeded }
        return output
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }

    /// The JSON `JSONEncoder` with `.sortedKeys` writes for `state`, assembled one dictionary entry at a time. Encoding the whole state at
    /// once builds a tree of intermediate values about ten times the size of the output; this keeps the peak near twice the output.
    static func encodePlaintext(_ state: HistoryState) throws -> Data {
        let encoder = Self.encoder
        func entries<V: Encodable>(_ dictionary: [String: V], into out: inout Data) throws {
            out.append(UInt8(ascii: "{"))
            var first = true
            for key in dictionary.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                if !first { out.append(UInt8(ascii: ",")) }
                first = false
                try autoreleasepool {
                    out.append(try encoder.encode(key))
                    out.append(UInt8(ascii: ":"))
                    out.append(try encoder.encode(dictionary[key]!))
                }
            }
            out.append(UInt8(ascii: "}"))
        }
        var out = Data()
        out.reserveCapacity(1 << 16)
        out.append(Data("{\"hidden\":".utf8))
        try entries(state.hidden, into: &out)
        out.append(Data(",\"limits\":".utf8))
        out.append(try encoder.encode(state.limits))
        out.append(Data(",\"revision\":".utf8))
        out.append(try encoder.encode(state.revision))
        out.append(Data(",\"salt\":".utf8))
        out.append(try encoder.encode(state.salt))
        out.append(Data(",\"users\":".utf8))
        out.append(try encoder.encode(state.users))
        out.append(Data(",\"visible\":".utf8))
        try entries(state.visible, into: &out)
        out.append(Data(",\"watermark\":".utf8))
        out.append(try encoder.encode(state.watermark))
        out.append(UInt8(ascii: "}"))
        return out
    }

    public static func restore(encryptedArchive data: Data, using key: SymmetricKey) throws -> ConnectionHistoryStore {
        guard key.bitCount == 256, data.count <= 128 * 1024 * 1024 else { throw HistoryError.archiveInvalid }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let envelope = try decoder.decode(HistoryEnvelope.self, from: data)
        guard envelope.format == "OpenConnection.History" else { throw HistoryError.archiveInvalid }
        guard envelope.version == 1 else { throw HistoryError.unsupportedVersion }
        let box = try AES.GCM.SealedBox(combined: envelope.sealed)
        let plaintext = try AES.GCM.open(box, using: key, authenticating: envelope.authenticated)
        let state = try decoder.decode(HistoryState.self, from: plaintext)
        guard state.revision == envelope.revision else { throw HistoryError.archiveInvalid }
        return try ConnectionHistoryStore(restoring: state)
    }

    /// Atomic ciphertext replacement; host-owned directory must already exist. Sole-writer required.
    /// No plaintext history is written. This is not secure erasure of older archives/backups.
    /// A state that has not changed since the last save to the same file with the same key (no operation ran, so neither the revision nor the
    /// watermark moved) is not encoded and written again: the host saves on a timer, and an idle machine would otherwise rebuild and rewrite
    /// the same archive all day.
    public func saveEncrypted(to url: URL, using key: SymmetricKey) throws {
        try saveEncrypted(to: url, using: key, beforeRename: { _ in })
    }

    /// `beforeRename` sees the finished temporary file just before it replaces `url` (tests assert its mode there).
    /// The temporary file is created with mode 0600, so no file with the data is ever wider than that, not even for an instant.
    func saveEncrypted(to url: URL, using key: SymmetricKey, beforeRename: @Sendable (URL) throws -> Void) throws {
        let mark = SaveMark(revision: state.revision, watermark: state.watermark, path: url.path, key: SHA256.hash(data: key.withUnsafeBytes { Data($0) }))
        if mark == lastSave, FileManager.default.fileExists(atPath: url.path) { return }
        let data = try encryptedArchive(using: key)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        // O_EXCL: a fresh file of ours (never a planted one or a link), mode 0600 from the first instant (the umask can only narrow it).
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        close(descriptor)
        do {
            // The existing file is rewritten in place (no replacement), so it keeps mode 0600.
            try data.write(to: temporary, options: [.completeFileProtectionUnlessOpen])
            try beforeRename(temporary)
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        lastSave = mark
    }
    public static func loadEncrypted(from url: URL, using key: SymmetricKey) throws -> ConnectionHistoryStore {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attrs[.size] as? NSNumber, size.intValue >= 0, size.intValue <= 128 * 1024 * 1024 else { throw HistoryError.archiveInvalid }
        return try restore(encryptedArchive: Data(contentsOf: url), using: key)
    }
}
