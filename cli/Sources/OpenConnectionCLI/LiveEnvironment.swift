import Clocks
import FileSystemPort
import Foundation
import Darwin
import Security
import PolicyWire
import TrafficStats

extension CLIEnvironment {
    /// The real process environment: standard streams, files, the clock and the pinned XPC client. The entry point builds the one clock.
    public static func live(clock: any WallClock) -> CLIEnvironment {
        var env = CLIEnvironment(
            connect: { try ServiceConnector.connect($0) },
            stdout: HandleSink(.standardOutput), stderr: HandleSink(.standardError),
            readFile: { path in
                do { return try readBounded(path) } catch let error as CLIError { throw error } catch { throw CLIError.failure("cannot read \(path)") }
            },
            readStandardInput: { FileHandle.standardInput.readDataToEndOfFile() },
            writeFile: { path, data, replace in try writeOwnerOnly(data, to: path, replacing: replace) },
            now: { clock.now() },
            sleep: { try await clock.sleep(for: $0) },
            timeZone: .current, environment: ProcessInfo.processInfo.environment,
            currentUserID: getuid(),
            userIDForName: { name in name.withCString { getpwnam($0) }.map { $0.pointee.pw_uid } },
            clientOrigin: { ServiceConnector.ownOrigin() }, programIdentity: { try ProgramIdentity.read(path: $0) },
            isAppleProgram: { ProgramIdentity.isApple(path: $0) },
            readListFile: { path, folder in try inWords { try FolderFiles.read(path, below: folder) } },
            writeListFile: { data, path, folder, replacing in try inWords { try FolderFiles.write(data, as: path, in: folder, replacing: replacing) } },
            listFileExists: { name, folder in try inWords { try FolderFiles.exists(name, in: folder) } },
            publicSuffixTest: { enclosingApp().flatMap { try? PublicSuffixList.load(from: $0) }.map { list in { list.isPublicSuffix($0) } } })
        env.installedService = ownTeam().map(ConnectionOptions.installed(team:))
        env.removeLeftoverDestinations = { try LeftoverDestinations.remove(in: LeftoverDestinations.folder) }
        return env
    }

    /// Enough for a saved configuration with a million list entries. A device such as `/dev/zero` never ends, so the read has to.
    static let maximumFileBytes = 256 * 1024 * 1024
    static func readBounded(_ path: String, limit: Int = maximumFileBytes) throws -> Data {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        var data = Data()
        while data.count <= limit, let part = try handle.read(upToCount: min(1 << 20, limit + 1 - data.count)), !part.isEmpty { data.append(part) }
        guard data.count <= limit else { throw CLIError.failure("\(path) is larger than \(limit / (1024 * 1024)) MiB") }
        return data
    }

    /// What went wrong with a file of a folder, as this tool reports it.
    private static func inWords<T>(_ work: () throws -> T) throws -> T {
        do { return try work() } catch let error as FolderFileError { throw CLIError.failure(error.description) }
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

    /// The app this executable ships in (`….app/Contents/Helpers/`), also when it was started through a link.
    private static func enclosingApp() -> Bundle? {
        guard let path = Bundle.main.executablePath else { return nil }
        let helpers = URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent()
        guard helpers.path.hasSuffix(".app/Contents/Helpers") else { return nil }
        return Bundle(url: helpers.deletingLastPathComponent().deletingLastPathComponent())
    }

    /// The team that signed this tool, when it is the one that ships in the app. The signature of the running program tells that and its path does
    /// not: the path is that of the link it was started through, and a link in another folder must not make it listen to the environment.
    static func ownTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code, isSigned(code, as: ServiceNames.commandLineBundleIdentifier) else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
    /// Whether a running program has a valid signature with this identifier from a certificate Apple gave out. A tool built by hand has none (its
    /// signature is ad hoc) or another identifier, unless it was signed on purpose as this one, and then it trusts only its own team's service.
    static func isSigned(_ code: SecCode, as identifier: String) -> Bool {
        var requirement: SecRequirement?
        let text = "anchor apple generic and identifier \"\(identifier)\""
        guard SecRequirementCreateWithString(text as CFString, SecCSFlags(), &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
    }
}
