import Foundation
import EndpointSecurity
import PolicyService

/// Turns an Endpoint Security message into the service's event type. Pure data copy: the message is only valid inside the
/// ES callback, so nothing here keeps a pointer. Only exec and exit are converted; anything else yields nil.
enum ESEventConversion {
    static func event(from message: UnsafePointer<es_message_t>) -> ProcessLifecycleEvent? {
        switch message.pointee.event_type {
        case ES_EVENT_TYPE_NOTIFY_EXEC:
            // `target` is the process image after the exec (new pid version), which is what later network flows will carry.
            let process = message.pointee.event.exec.target.pointee
            return ProcessLifecycleEvent(
                kind: .exec, auditToken: bytes(process.audit_token), path: string(process.executable.pointee.path),
                signingID: string(process.signing_id), teamID: string(process.team_id), cdHash: cdHash(process.cdhash),
                isPlatformBinary: process.is_platform_binary, codeSigningFlags: process.codesigning_flags, sequence: message.pointee.seq_num)
        case ES_EVENT_TYPE_NOTIFY_EXIT:
            return ProcessLifecycleEvent(
                kind: .exit, auditToken: bytes(message.pointee.process.pointee.audit_token), exitStatus: message.pointee.event.exit.stat,
                sequence: message.pointee.seq_num)
        default:
            return nil
        }
    }

    /// nil for an empty token (ES uses length 0 for "not present", e.g. the team of a platform binary).
    static func string(_ token: es_string_token_t) -> String? {
        guard token.length > 0, token.length <= 4096, let data = token.data else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: data, count: token.length), as: UTF8.self)
    }
    static func bytes(_ token: audit_token_t) -> Data { withUnsafeBytes(of: token) { Data($0) } }
    static func cdHash(
        _ hash: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
    ) -> Data? {
        let data = withUnsafeBytes(of: hash) { Data($0) }
        // An image without a code directory reports all zeros.
        return data.allSatisfy { $0 == 0 } ? nil : data
    }
}
