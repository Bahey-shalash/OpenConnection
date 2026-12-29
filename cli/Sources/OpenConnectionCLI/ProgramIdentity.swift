import Foundation
import PolicyCore
import Security

/// A program on disk as the filter names it while it runs: the main executable's path and, when the signature is valid, its identifiers.
enum ProgramIdentity {
    /// `path` is an app bundle or an executable. Resources are not checked: that reads every file of a large app, and the filter does not
    /// do it for a running program either.
    static func read(path: String) throws -> ProcessIdentity {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError.failure("no program at \(path)") }
        let unsigned = Bundle(url: url)?.executablePath ?? url.path
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else { return ProcessIdentity(path: unsigned) }
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
            let information = raw as? [String: Any]
        else { return ProcessIdentity(path: unsigned) }
        let executable = (information[kSecCodeInfoMainExecutable as String] as? URL)?.path ?? unsigned
        guard SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil) == errSecSuccess else {
            return ProcessIdentity(path: executable)
        }
        return ProcessIdentity(
            path: executable, codeIdentifier: information[kSecCodeInfoIdentifier as String] as? String,
            teamIdentifier: information[kSecCodeInfoTeamIdentifier as String] as? String)
    }
}
