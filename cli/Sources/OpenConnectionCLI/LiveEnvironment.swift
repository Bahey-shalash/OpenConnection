import Clocks
import Foundation
import Darwin
import Security
import PolicyWire

extension CLIEnvironment {
    /// The real process environment: standard streams, files, the clock and the pinned XPC client. The entry point builds the one clock.
    public static func live(clock: any WallClock) -> CLIEnvironment {
        var env = CLIEnvironment(
            connect: { try ServiceConnector.connect($0) },
            stdout: HandleSink(.standardOutput), stderr: HandleSink(.standardError),
            readFile: { path in
                do { return try Data(contentsOf: URL(fileURLWithPath: path)) } catch { throw CLIError.failure("cannot read \(path)") }
            },
            readStandardInput: { FileHandle.standardInput.readDataToEndOfFile() },
            writeFile: { path, data, replace in
                let flags = O_WRONLY | O_CREAT | (replace ? O_TRUNC : O_EXCL)
                let fd = open(path, flags, 0o600)
                guard fd >= 0 else {
                    throw CLIError.failure(
                        errno == EEXIST ? "\(path) exists; use --force to replace it" : "cannot write \(path): \(String(cString: strerror(errno)))")
                }
                defer { close(fd) }
                try data.withUnsafeBytes { buffer in
                    var offset = 0
                    while offset < buffer.count {
                        let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                        guard n > 0 else { throw CLIError.failure("cannot write \(path)") }
                        offset += n
                    }
                }
            },
            now: { clock.now() },
            sleep: { try await clock.sleep(for: $0) },
            timeZone: .current, environment: ProcessInfo.processInfo.environment,
            currentUserID: getuid(),
            userIDForName: { name in name.withCString { getpwnam($0) }.map { $0.pointee.pw_uid } },
            clientOrigin: { ProcessAncestryClassifier().origin(ofProcess: getpid()) })
        env.installedService = bundledTeam().map(ConnectionOptions.installed(team:))
        return env
    }

    /// The signing team of this executable, when it runs from inside an app bundle (`….app/Contents/Helpers/`) and its signature is valid.
    static func bundledTeam() -> String? {
        guard Bundle.main.executablePath?.contains(".app/Contents/Helpers/") == true else { return nil }
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code, SecCodeCheckValidity(code, SecCSFlags(), nil) == errSecSuccess else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
