import Foundation
import Security
import CryptoKit
import Synchronization

/// Hashes the complete canonical DER SubjectPublicKeyInfo sequence from an X.509 certificate.
/// It never substitutes SecKeyCopyExternalRepresentation's algorithm-specific raw key format.
public enum SPKIFingerprint {
    public static func sha256(certificateDER data: Data) throws -> Data { Data(SHA256.hash(data: try subjectPublicKeyInfoDER(certificateDER: data))) }
    public static func subjectPublicKeyInfoDER(certificateDER data: Data) throws -> Data {
        let bytes = Array(data)
        guard bytes.count <= 1_048_576 else { throw ResolverError.invalidCertificate }
        let certificate = try DERElement.read(bytes, at: 0, limit: bytes.count)
        guard certificate.tag == 0x30, certificate.end == bytes.count else { throw ResolverError.invalidCertificate }
        let tbs = try DERElement.read(bytes, at: certificate.content, limit: certificate.end)
        guard tbs.tag == 0x30 else { throw ResolverError.invalidCertificate }
        var offset = tbs.content
        let first = try DERElement.read(bytes, at: offset, limit: tbs.end)
        if first.tag == 0xa0 { offset = first.end }
        // serialNumber, signature, issuer, validity, subject precede SubjectPublicKeyInfo.
        for expected: UInt8 in [0x02, 0x30, 0x30, 0x30, 0x30] {
            let element = try DERElement.read(bytes, at: offset, limit: tbs.end)
            guard element.tag == expected else { throw ResolverError.invalidCertificate }
            offset = element.end
        }
        let spki = try DERElement.read(bytes, at: offset, limit: tbs.end)
        guard spki.tag == 0x30 else { throw ResolverError.invalidCertificate }
        let algorithm = try DERElement.read(bytes, at: spki.content, limit: spki.end)
        guard algorithm.tag == 0x30 else { throw ResolverError.invalidCertificate }
        let bits = try DERElement.read(bytes, at: algorithm.end, limit: spki.end)
        guard bits.tag == 0x03, bits.end == spki.end, bits.content < bits.end, bytes[bits.content] == 0 else { throw ResolverError.invalidCertificate }
        return Data(bytes[spki.start..<spki.end])
    }
}
private struct DERElement {
    let tag: UInt8, start: Int, content: Int, end: Int
    static func read(_ bytes: [UInt8], at start: Int, limit: Int) throws -> Self {
        guard start >= 0, limit <= bytes.count, start + 2 <= limit else { throw ResolverError.invalidCertificate }
        let tag = bytes[start]
        let lengthByte = bytes[start + 1]
        var cursor = start + 2
        var length = Int(lengthByte)
        if lengthByte & 0x80 != 0 {
            let count = Int(lengthByte & 0x7f)
            guard count > 0, count <= 4, cursor + count <= limit, bytes[cursor] != 0 else { throw ResolverError.invalidCertificate }
            length = 0
            for byte in bytes[cursor..<cursor + count] { length = length << 8 | Int(byte) }
            guard length >= 128 else { throw ResolverError.invalidCertificate }
            cursor += count
        }
        guard length <= limit - cursor else { throw ResolverError.invalidCertificate }
        return Self(tag: tag, start: start, content: cursor, end: cursor + length)
    }
}

/// Custom anchors are reachable only through internal test constructors, never the public transport API.
struct TLSVerificationContext: Sendable {
    let testAnchorsDER: [Data]?
    /// Evaluation date for test anchors only: the synthetic fixture certificate is valid for the longest period Apple's
    /// policy accepts (397 days), so tests evaluate it at a fixed date inside that window instead of expiring.
    let testVerifyDate: Date?
    init(testAnchorsDER: [Data]? = nil, testVerifyDate: Date? = nil) {
        self.testAnchorsDER = testAnchorsDER
        self.testVerifyDate = testVerifyDate
    }
    var usesTestAnchors: Bool { testAnchorsDER != nil }
    func evaluate(_ trust: SecTrust, serverName: String, spkiSHA256: Data?) -> Bool { refusal(trust, serverName: serverName, spkiSHA256: spkiSHA256) == nil }
    /// Nil when the chain is trusted for `serverName` and matches the pin; otherwise why the handshake is refused:
    /// `invalidCertificate` for a certificate that does not cover the name or cannot be read, `pinMismatch` for a wrong key,
    /// `trustFailure` for any other failed evaluation (untrusted root, expired, revoked).
    func refusal(_ trust: SecTrust, serverName: String, spkiSHA256: Data?) -> ResolverError? {
        guard SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, serverName as CFString)) == errSecSuccess else { return .trustFailure }
        if let roots = testAnchorsDER {
            let anchors = roots.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            guard !anchors.isEmpty, anchors.count == roots.count,
                SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
                SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess
            else { return .trustFailure }
            SecTrustSetNetworkFetchAllowed(trust, false)
            if let date = testVerifyDate { SecTrustSetVerifyDate(trust, date as CFDate) }
        }
        var failure: CFError?
        guard SecTrustEvaluateWithError(trust, &failure) else {
            return failure.map { CFErrorGetCode($0) == Int(errSecHostNameMismatch) } == true ? .invalidCertificate : .trustFailure
        }
        if let expected = spkiSHA256 {
            guard expected.count == 32 else { return .pinMismatch }
            guard let certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = certificates.first,
                let fingerprint = try? SPKIFingerprint.sha256(certificateDER: SecCertificateCopyData(leaf) as Data)
            else { return .invalidCertificate }
            return zip(expected, fingerprint).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0 ? nil : .pinMismatch
        }
        return nil
    }
}

/// Why a verify block refused the handshake. Network.framework reports a refused handshake only as a TLS failure, so the
/// connection that installed the block keeps the reason here and reports it in place of `transport` (BUG-RES-01).
final class TLSRefusal: Sendable {
    private struct State {
        var reason: ResolverError?
        var report: (@Sendable (ResolverError) -> Void)?
    }
    private let state = Mutex(State())
    /// Calls `report`, on the queue of the verify block, when it refuses. For a connection that does not show a refusal in its own state.
    func whenRefused(_ report: @escaping @Sendable (ResolverError) -> Void) { state.withLock { $0.report = report } }
    /// The verify block for one handshake: records why it refused, and completes with the verdict.
    func verify(_ context: TLSVerificationContext, serverName: String, spkiSHA256: Data?) -> sec_protocol_verify_t {
        { [self] _, trust, complete in
            let refused = context.refusal(sec_trust_copy_ref(trust).takeRetainedValue(), serverName: serverName, spkiSHA256: spkiSHA256)
            if let refused {
                let report = state.withLock { state in
                    state.reason = state.reason ?? refused
                    return state.report
                }
                report?(refused)
            }
            complete(refused == nil)
        }
    }
    /// The refusal if the verify block refused the handshake, else `error`.
    func error(or error: Error) -> Error { recorded ?? error }
    var recorded: ResolverError? { state.withLock { $0.reason } }
}
