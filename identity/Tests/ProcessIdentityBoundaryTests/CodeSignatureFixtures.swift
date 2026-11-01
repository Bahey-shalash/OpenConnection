import AuditTokenSupport
import Darwin
import Foundation
import SharedTestSupport
import Testing

@testable import ProcessIdentityBoundary

/// What the real-Security suites build and start: executables compiled by `swiftc` into a scratch folder (one left unsigned with
/// `-no_adhoc_codesign`, the others ad hoc signed by the linker) and the child processes run from them. Nothing is signed by hand, no
/// identity is used, no app is launched. A suite keeps one on a stored property; the children are ended and the folder removed when the
/// test ends.
final class CodeSignatureFixtures: @unchecked Sendable {
    static let helperSource = """
        import Foundation
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count) }
        }
        precondition(status == KERN_SUCCESS)
        let bytes = withUnsafeBytes(of: &token) { Array($0) }
        print(bytes.map { String(format: "%02x", $0) }.joined())
        fflush(stdout)
        sleep(120)
        // VARIANT
        """

    let scratch = ScratchFolder("oc-identity")
    private let lock = NSLock()
    private var children: [Process] = []

    deinit {
        for child in children where child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
        // Tests that tampered with permissions must not leave a folder the scratch cleanup cannot remove.
        let enumerator = FileManager.default.enumerator(at: scratch.url, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
    }

    /// A new empty directory for one test's files.
    func directory() throws -> URL { try scratch.directory() }

    /// Compiles the helper. `unsigned` asks the linker not to add its ad hoc signature. `variant` changes the bytes.
    func build(_ name: String, in directory: URL, unsigned: Bool = false, variant: String = "a") throws -> URL {
        let source = directory.appendingPathComponent(name + ".swift")
        let output = directory.appendingPathComponent(name)
        try Self.helperSource.replacingOccurrences(of: "// VARIANT", with: "// variant \(variant)\nlet marker = \"\(variant)\"; _ = marker").write(
            to: source, atomically: true, encoding: .utf8)
        var arguments = ["-O"]
        if unsigned { arguments += ["-Xlinker", "-no_adhoc_codesign"] }
        try compile(source: source, output: output, in: directory, arguments: arguments)
        return output
    }

    /// Builds a small ad hoc signed executable whose size leaves room to tamper inside the executable pages.
    func buildAdHocExecutable(_ name: String, in directory: URL) throws -> URL {
        let source = directory.appendingPathComponent(name + ".swift")
        let output = directory.appendingPathComponent(name)
        let text = "import Foundation\nlet text = \"\(name)\"\nprint(text, String(repeating: \"x\", count: 20_000))\n"
        try text.write(to: source, atomically: true, encoding: .utf8)
        try compile(source: source, output: output, in: directory, arguments: ["-O"])
        return output
    }

    private func compile(source: URL, output: URL, in directory: URL, arguments extra: [String]) throws {
        let swiftc = Process()
        swiftc.executableURL = URL(fileURLWithPath: IntegrationEnvironment.swiftCompilerPath)
        swiftc.arguments = extra + ["-module-cache-path", directory.appendingPathComponent("modules").path, source.path, "-o", output.path]
        let sink = Pipe()
        swiftc.standardOutput = sink
        swiftc.standardError = sink
        do { try swiftc.run() } catch { try Test.cancel("swiftc is not available: \(error)") }
        // Drain so a chatty compiler can never block on a full pipe.
        let log = sink.fileHandleForReading.readDataToEndOfFile()
        swiftc.waitUntilExit()
        guard swiftc.terminationStatus == 0 else { try Test.cancel("swiftc could not build the fixture: \(String(decoding: log, as: UTF8.self))") }
    }

    /// Starts the helper and reads its own audit token from the first line it prints.
    func launch(_ executable: URL) throws -> (process: Process, token: Data) {
        let process = Process()
        process.executableURL = executable
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        track(process)
        var line = Data()
        let handle = out.fileHandleForReading
        while !line.contains(0x0a) {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            line.append(chunk)
        }
        let hex = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        var token = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { break }
            token.append(byte)
            index = next
        }
        #expect(token.count == AuditProcessIdentity.auditTokenByteCount, "helper did not print its audit token: \(hex)")
        return (process, token)
    }

    /// A running Apple platform binary and the audit token the kernel gives for its pid.
    func startSleeper() throws -> (process: Process, token: Data) {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        track(sleeper)
        var token = Data(count: AuditProcessIdentity.auditTokenByteCount)
        let found = token.withUnsafeMutableBytes { oc_audit_token_for_pid(sleeper.processIdentifier, $0.baseAddress, $0.count) }
        guard found == 0 else { try Test.cancel("no audit token for the child process (\(found))") }
        return (sleeper, token)
    }

    /// The token of a process that has already exited.
    func tokenOfAnExitedProcess() throws -> Data {
        let (child, token) = try startSleeper()
        child.terminate()
        child.waitUntilExit()
        return token
    }

    private func track(_ process: Process) { lock.withLock { children.append(process) } }
}
