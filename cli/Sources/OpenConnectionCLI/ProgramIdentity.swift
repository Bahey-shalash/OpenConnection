import Foundation
import PolicyCore
import Security

/// A program on disk as the filter names it while it runs: the main executable's path and, when the signature is valid, its identifiers.
enum ProgramIdentity {
    /// `path` is an app bundle or an executable. Resources are not checked: that reads every file of a large app, and the filter does not
    /// do it for a running program either.
    static func read(path: String) throws -> ProcessIdentity {
        // The filter names a running program by the file it runs from: links are followed and `/private` stays, unlike in a standardized URL.
        guard let real = realFile(path) else { throw CLIError.failure("no program at \(path)") }
        let url = URL(fileURLWithPath: real)
        let unsigned = Bundle(url: url)?.executablePath.map { realFile($0) ?? $0 } ?? real
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else { return ProcessIdentity(path: unsigned) }
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
            let information = raw as? [String: Any]
        else { return ProcessIdentity(path: unsigned) }
        let executable = (information[kSecCodeInfoMainExecutable as String] as? URL).map { realFile($0.path) ?? $0.path } ?? unsigned
        guard SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil) == errSecSuccess else {
            return ProcessIdentity(path: executable, signatureTrusted: false)
        }
        return ProcessIdentity(
            path: executable, codeIdentifier: information[kSecCodeInfoIdentifier as String] as? String,
            teamIdentifier: information[kSecCodeInfoTeamIdentifier as String] as? String, signatureTrusted: satisfies(code, "anchor apple generic"))
    }

    /// Whether the signature holds and meets the requirement.
    private static func satisfies(_ code: SecStaticCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, SecCSFlags(), &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
    }

    private static func realFile(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Whether Apple itself signed the program, which is how the service tells macOS's own programs. Anything it cannot check is not Apple's.
    static func isApple(path: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, SecCSFlags(), &code) == errSecSuccess, let code,
            SecRequirementCreateWithString("anchor apple" as CFString, SecCSFlags(), &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
    }
}
