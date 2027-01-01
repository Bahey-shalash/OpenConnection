import Foundation
import Security
import CryptoKit
import AppKit
import os

/// Who signed a program, read from its signature on disk for the monitor's inspector. The contents are not validated (that
/// hashes every file of a large app); the filter checks signatures itself when it decides. Who signed it is checked: a file can claim any
/// certificate name and Apple's platform number for itself.
public struct CodeSignatureInfo: Equatable, Sendable {
    public var identifier: String?
    public var teamIdentifier: String?
    /// Common name of the signing certificate ("Developer ID Application: …", "Software Signing"), when Apple issued it.
    public var signer: String?
    /// Signed without an identity, or with a certificate Apple did not issue.
    public var adHoc = false
    /// Signed by Apple itself, which is how the service tells the programs that "Allow apps from Apple" covers.
    public var appleSigned = false
    /// The same, and part of macOS. Apple's developer tools (`git`) are not.
    public var platformBinary = false

    public var signerDescription: String {
        if platformBinary { return tr("Apple (part of macOS)") }
        if appleSigned { return tr("Apple") }
        if let signer { return Self.maker(signer) }
        return adHoc ? tr("No known maker") : tr("Not signed")
    }

    /// The same as a line under the name of an app that asks to connect.
    var makerSentence: String {
        if platformBinary { return tr("By Apple, part of macOS") }
        if appleSigned { return tr("By %@", "Apple") }
        guard let signer else { return tr("Nobody vouches for this app: it is not signed by a known maker") }
        let maker = Self.maker(signer)
        return signer.contains(": ") ? tr("By %@", maker) : maker
    }

    /// "Example Inc." for the certificate "Developer ID Application: Example Inc. (ABCDE12345)".
    static func maker(_ certificate: String) -> String {
        if certificate == "Apple Mac OS Application Signing" { return tr("From the App Store") }
        guard let colon = certificate.range(of: ": ") else { return certificate }
        let name = certificate[colon.upperBound...]
        guard name.hasSuffix(")"), let bracket = name.range(of: " (", options: .backwards) else { return String(name) }
        return String(name[..<bracket.lowerBound])
    }

    /// nil when the file is not on this Mac.
    public static func read(path: String) -> CodeSignatureInfo? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return CodeSignatureInfo() }
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess, let info = raw as? [String: Any]
        else { return CodeSignatureInfo() }
        var result = CodeSignatureInfo()
        result.identifier = info[kSecCodeInfoIdentifier as String] as? String
        result.teamIdentifier = info[kSecCodeInfoTeamIdentifier as String] as? String
        let leaf = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
        let issuedByApple = leaf != nil && satisfies(code, "anchor apple generic")
        if let leaf, issuedByApple {
            var name: CFString?
            if SecCertificateCopyCommonName(leaf, &name) == errSecSuccess { result.signer = name as String? }
        }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        result.adHoc = flags & 0x2 != 0 || (leaf != nil && !issuedByApple)  // kSecCodeSignatureAdhoc
        result.appleSigned = satisfies(code, "anchor apple")
        result.platformBinary = result.appleSigned && ((info[kSecCodeInfoPlatformIdentifier as String] as? NSNumber)?.intValue ?? 0) != 0
        return result
    }

    /// Whether the signature meets a code requirement. The program's files are not read, so this costs under a millisecond.
    private static func satisfies(_ code: SecStaticCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// Whether the program file is what its developer signed, with a certificate from Apple. Reads the file, but not the rest of its app.
    public static func isIntact(path: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement) == errSecSuccess
        else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSCheckAllArchitectures), requirement) == errSecSuccess
    }

    /// Which file stood at the path, without reading it. An update puts another one there, or changes this one.
    private struct FileState: Equatable {
        let volume: dev_t, file: ino_t, size: off_t, changed: Int, nanoseconds: Int
        init?(path: String) {
            var found = stat()
            guard stat(path, &found) == 0 else { return nil }
            (volume, file, size) = (found.st_dev, found.st_ino, found.st_size)
            (changed, nanoseconds) = (found.st_ctimespec.tv_sec, found.st_ctimespec.tv_nsec)
        }
    }
    private struct Kept {
        let file: FileState?, info: CodeSignatureInfo?
    }
    private static let cache = OSAllocatedUnfairLock(initialState: [String: Kept]())
    static func forgetAll() { cache.withLock { $0 = [:] } }
    private static func kept(_ path: String, _ file: FileState?) -> Kept? { cache.withLock { $0[path] }.flatMap { $0.file == file ? $0 : nil } }
    /// `read`, remembered until the app rests without a window or another program stands there. For what has to answer at once.
    public static func known(path: String) -> CodeSignatureInfo? {
        let file = FileState(path: path)
        if let hit = kept(path, file) { return hit.info }
        let value = read(path: path)
        cache.withLock { $0[path] = Kept(file: file, info: value) }
        return value
    }
    /// The same with the reading off the main thread.
    @MainActor public static func load(path: String) async -> CodeSignatureInfo? {
        if let hit = kept(path, FileState(path: path)) { return hit.info }
        let value = await Task.detached(priority: .utility) { known(path: path) }.value
        if value?.adHoc != true { KnownPrograms.shared.learn(identifier: value?.identifier, team: value?.teamIdentifier, path: path) }
        return value
    }

    /// SHA-256 of the program file, read in 1 MB pieces off the main thread.
    public static func sha256(path: String) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
    /// Opens VirusTotal's page for the program's hash in the browser (LuLu's check). Only the hash goes in the address;
    /// nothing is uploaded, and VirusTotal answers from what it already knows.
    @MainActor public static func openVirusTotal(path: String) async -> Bool {
        guard let hash = await sha256(path: path), let url = URL(string: "https://www.virustotal.com/gui/file/" + hash) else { return false }
        return NSWorkspace.shared.open(url)
    }

    public static func userName(_ uid: UInt32) -> String {
        guard let entry = getpwuid(uid), let name = entry.pointee.pw_name else { return tr("User %lld", Int(uid)) }
        return String(cString: name)
    }
}
