import EndpointSecurity
import Foundation
import PolicyWire
import Testing

@testable import EndpointSecurityPlatform

/// The Endpoint Security messages the extension converts, built by hand in zeroed memory: nothing here needs the endpoint-security.client
/// entitlement.
struct ESEventConversionTests {
    // MARK: helpers

    private func auditToken(_ data: Data) -> audit_token_t { data.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) } }

    /// Endpoint Security structs have no Swift initializers (they hold unions), so they are built in zeroed memory.
    private func zeroed<T>(_ type: T.Type) -> UnsafeMutablePointer<T> {
        UnsafeMutableRawPointer(calloc(1, MemoryLayout<T>.size)!).bindMemory(to: T.self, capacity: 1)
    }

    private func setHash(_ process: UnsafeMutablePointer<es_process_t>, _ value: UInt8) {
        withUnsafeMutableBytes(of: &process.pointee.cdhash) { for i in 0..<$0.count { $0[i] = value } }
    }

    private func execMessage(
        _ token: Data, path: String, signingID: String, team: String?, platform: Bool, hash: UInt8, sequence: UInt64,
        _ body: (UnsafePointer<es_message_t>) -> Void
    ) {
        let cPath = strdup(path)!
        let cSigning = strdup(signingID)!
        let cTeam = team.map { strdup($0)! }
        let file = zeroed(es_file_t.self)
        let target = zeroed(es_process_t.self)
        let message = zeroed(es_message_t.self)
        defer {
            free(cPath)
            free(cSigning)
            if let cTeam { free(cTeam) }
            free(file)
            free(target)
            free(message)
        }
        file.pointee.path = es_string_token_t(length: path.utf8.count, data: UnsafePointer(cPath))
        target.pointee.audit_token = auditToken(token)
        target.pointee.executable = file
        target.pointee.signing_id = es_string_token_t(length: signingID.utf8.count, data: UnsafePointer(cSigning))
        target.pointee.team_id = team.map { es_string_token_t(length: $0.utf8.count, data: UnsafePointer(cTeam!)) } ?? es_string_token_t(length: 0, data: nil)
        target.pointee.is_platform_binary = platform
        target.pointee.codesigning_flags = 0x2000_0001
        setHash(target, hash)
        message.pointee.event_type = ES_EVENT_TYPE_NOTIFY_EXEC
        message.pointee.seq_num = sequence
        message.pointee.event.exec.target = target
        body(UnsafePointer(message))
    }

    private func exitMessage(_ token: Data, status: Int32, sequence: UInt64, _ body: (UnsafePointer<es_message_t>) -> Void) {
        let process = zeroed(es_process_t.self)
        let message = zeroed(es_message_t.self)
        defer {
            free(process)
            free(message)
        }
        process.pointee.audit_token = auditToken(token)
        message.pointee.event_type = ES_EVENT_TYPE_NOTIFY_EXIT
        message.pointee.seq_num = sequence
        message.pointee.process = process
        message.pointee.event.exit.stat = status
        body(UnsafePointer(message))
    }

    // MARK: conversion

    @Test("an exec message becomes an event with the kernel's signing facts")
    func execMessageBecomesAnEventWithTheKernelsSigningFacts() throws {
        let tokenBytes = FakeAuditToken.make(41)
        var converted: ProcessLifecycleEvent?
        execMessage(tokenBytes, path: "/usr/bin/curl", signingID: "com.apple.curl", team: nil, platform: true, hash: 0xAB, sequence: 7) {
            converted = ESEventConversion.event(from: $0)
        }
        let event = try #require(converted)
        #expect(event.kind == .exec)
        #expect(event.auditToken == tokenBytes)
        #expect(event.path == "/usr/bin/curl")
        #expect(event.signingID == "com.apple.curl")
        #expect(event.teamID == nil, "an empty ES string means not present")
        #expect(event.cdHash == Data(repeating: 0xAB, count: 20))
        #expect(event.isPlatformBinary == true)
        #expect(event.codeSigningFlags == 0x2000_0001)
        #expect(event.sequence == 7)
        var third: ProcessLifecycleEvent?
        execMessage(
            tokenBytes, path: "/Applications/X.app/Contents/MacOS/X", signingID: "com.example.x", team: "ABCDE12345", platform: false, hash: 0, sequence: 8
        ) { third = ESEventConversion.event(from: $0) }
        #expect(third?.teamID == "ABCDE12345")
        #expect(third?.cdHash == nil, "all zeros means no code directory")
    }

    @Test("exit message becomes an event for the exiting process")
    func exitMessageBecomesAnEventForTheExitingProcess() throws {
        let tokenBytes = FakeAuditToken.make(42)
        var converted: ProcessLifecycleEvent?
        exitMessage(tokenBytes, status: 0x100, sequence: 9) { converted = ESEventConversion.event(from: $0) }
        #expect(converted == ProcessLifecycleEvent(kind: .exit, auditToken: tokenBytes, exitStatus: 0x100, sequence: 9))
    }

    @Test("other event types are ignored")
    func otherEventTypesAreIgnored() {
        let message = zeroed(es_message_t.self)
        defer { free(message) }
        message.pointee.event_type = ES_EVENT_TYPE_NOTIFY_FORK
        #expect(ESEventConversion.event(from: UnsafePointer(message)) == nil)
        #expect(ESProcessLifecycleSource.subscribedEvents == [ES_EVENT_TYPE_NOTIFY_EXEC, ES_EVENT_TYPE_NOTIFY_EXIT])
    }
}
