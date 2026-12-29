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
            writeFile: { path, data, replace in try writeOwnerOnly(data, to: path, replacing: replace) },
            now: { clock.now() },
            sleep: { try await clock.sleep(for: $0) },
            timeZone: .current, environment: ProcessInfo.processInfo.environment,
            currentUserID: getuid(),
            userIDForName: { name in name.withCString { getpwnam($0) }.map { $0.pointee.pw_uid } },
            clientOrigin: { ProcessAncestryClassifier().origin(ofProcess: getpid()) }, programIdentity: { try ProgramIdentity.read(path: $0) },
            readListFile: { try PolicyFolder.read($0, below: $1) }, writeListFile: { try PolicyFolder.write($0, as: $1, in: $2) })
        env.installedService = bundledTeam().map(ConnectionOptions.installed(team:))
        return env
    }

    /// Writes `data` to a file only its owner can read. An existing file is an error unless `replacing`; it is then replaced in one step,
    /// so a write that fails (a full disk) leaves the old backup whole. A device or a pipe (`/dev/stdout`) is written to directly.
    static func writeOwnerOnly(_ data: Data, to path: String, replacing: Bool) throws {
        var status = stat()
        let exists = stat(path, &status) == 0
        let special = replacing && exists && status.st_mode & S_IFMT != S_IFREG
        // The file behind a symbolic link is replaced, not the link.
        let target = exists ? URL(fileURLWithPath: path).resolvingSymlinksInPath().path : path
        let atomic = replacing && !special
        let destination = atomic ? "\(target).\(UUID().uuidString).tmp" : target
        let descriptor = open(destination, O_WRONLY | (special ? 0 : O_CREAT | O_EXCL), 0o600)
        guard descriptor >= 0 else {
            throw CLIError.failure(
                errno == EEXIST ? "\(path) exists; use --force to replace it" : "cannot write \(path): \(String(cString: strerror(errno)))")
        }
        do {
            defer { close(descriptor) }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    guard written > 0 else { throw CLIError.failure("cannot write \(path): \(String(cString: strerror(errno)))") }
                    offset += written
                }
            }
        } catch {
            if atomic { unlink(destination) }
            throw error
        }
        guard atomic, rename(destination, target) != 0 else { return }
        let reason = String(cString: strerror(errno))
        unlink(destination)
        throw CLIError.failure("cannot write \(path): \(reason)")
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
