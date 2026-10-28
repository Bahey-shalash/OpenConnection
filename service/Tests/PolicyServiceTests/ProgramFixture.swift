import XCTest
import Foundation

/// Real programs for the application-change tests: built with the toolchain (the linker adds its ad hoc signature), started as
/// child processes, each printing its own audit token. Nothing is signed by hand and no identity is used.
final class ProgramFixture {
    static let source = """
        import Foundation
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count) }
        }
        precondition(status == KERN_SUCCESS)
        print(withUnsafeBytes(of: &token) { Array($0) }.map { String(format: "%02x", $0) }.joined())
        fflush(stdout)
        sleep(120)
        // VARIANT
        """
    let directory: URL
    private(set) var children: [Process] = []

    init() throws {
        directory = URL(fileURLWithPath: "/private/tmp/oc-service-programs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit {
        stopAll()
        try? FileManager.default.removeItem(at: directory)
    }

    func stopAll() {
        for child in children { stop(child) }
        children.removeAll()
    }

    /// Builds a program named `name` with distinct bytes per `variant`. Replaces the file when it exists (rename over it).
    @discardableResult
    func build(_ name: String, variant: String) throws -> URL {
        let sourceFile = directory.appendingPathComponent("\(name)-\(variant).swift")
        let scratch = directory.appendingPathComponent("\(name)-\(variant).bin")
        let target = directory.appendingPathComponent(name)
        try Self.source.replacingOccurrences(of: "// VARIANT", with: "let marker = \"\(variant)\"; _ = marker").write(
            to: sourceFile, atomically: true, encoding: .utf8)
        let swiftc = Process()
        swiftc.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        swiftc.arguments = ["-O", "-module-cache-path", directory.appendingPathComponent("modules").path, sourceFile.path, "-o", scratch.path]
        let sink = Pipe()
        swiftc.standardOutput = sink
        swiftc.standardError = sink
        do { try swiftc.run() } catch { throw XCTSkip("swiftc is not available: \(error)") }
        let log = sink.fileHandleForReading.readDataToEndOfFile()
        swiftc.waitUntilExit()
        guard swiftc.terminationStatus == 0 else { throw XCTSkip("swiftc could not build the fixture: \(String(decoding: log, as: UTF8.self))") }
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: scratch)
        } else {
            try FileManager.default.moveItem(at: scratch, to: target)
        }
        return target
    }

    /// Starts the program and returns its own audit token.
    func launch(_ executable: URL) throws -> (process: Process, token: Data) {
        let process = Process()
        process.executableURL = executable
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        children.append(process)
        var line = Data()
        while !line.contains(0x0a) {
            let chunk = out.fileHandleForReading.availableData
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
        XCTAssertEqual(token.count, 32, "the program did not print its audit token: \(hex)")
        return (process, token)
    }
    /// `waitUntilExit` spins a run loop and can stall on a cooperative thread; poll instead.
    func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        for _ in 0..<500 where process.isRunning { usleep(10_000) }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            for _ in 0..<500 where process.isRunning { usleep(10_000) }
        }
    }
}
