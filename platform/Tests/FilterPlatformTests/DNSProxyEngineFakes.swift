import DNSResolver
import Foundation

@testable import DNSProxyCore

/// Datagram flow driven entirely by the test: scripted reads, captured writes.
final class FakeDatagramFlow: DNSDatagramIO, @unchecked Sendable {
    typealias Peer = Int
    private let lock = NSLock()
    private var reads: [CheckedContinuation<[(Data, Int)], Error>] = []
    private var queued: [Result<[(Data, Int)], Error>] = []
    private(set) var written: [(Data, Int)] = []
    private(set) var closed = false
    var openError: Error?
    func open() async throws { if let openError { throw openError } }
    func push(_ datagrams: [(Data, Int)]) { deliver(.success(datagrams)) }
    func fail() { deliver(.failure(NSError(domain: "fake", code: 1))) }
    private func deliver(_ result: Result<[(Data, Int)], Error>) {
        lock.lock()
        if let waiting = reads.first {
            reads.removeFirst()
            lock.unlock()
            waiting.resume(with: result)
        } else {
            queued.append(result)
            lock.unlock()
        }
    }
    func read() async throws -> [(Data, Int)] {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: NSError(domain: "fake", code: 2))
                return
            }
            if !queued.isEmpty {
                let next = queued.removeFirst()
                lock.unlock()
                continuation.resume(with: next)
                return
            }
            reads.append(continuation)
            lock.unlock()
        }
    }
    func write(_ data: Data, to peer: Int) async throws { lock.withLock { written.append((data, peer)) } }
    func close(_ error: Error?) {
        lock.lock()
        closed = true
        let waiting = reads
        reads.removeAll()
        lock.unlock()
        for continuation in waiting { continuation.resume(throwing: NSError(domain: "fake", code: 3)) }
    }
    var writes: [(Data, Int)] {
        lock.lock()
        defer { lock.unlock() }
        return written
    }
    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }
}
final class FakeStreamFlow: DNSStreamIO, @unchecked Sendable {
    private let lock = NSLock()
    private var reads: [CheckedContinuation<Data, Error>] = []
    private var queued: [Result<Data, Error>] = []
    private var chunks: [Data] = []
    private var writesAtFirstClose: Int?
    private(set) var closed = false
    func open() async throws {}
    func push(_ data: Data) { deliver(.success(data)) }
    func endOfStream() { deliver(.success(Data())) }
    private func deliver(_ result: Result<Data, Error>) {
        lock.lock()
        if let waiting = reads.first {
            reads.removeFirst()
            lock.unlock()
            waiting.resume(with: result)
        } else {
            queued.append(result)
            lock.unlock()
        }
    }
    func read() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: NSError(domain: "fake", code: 2))
                return
            }
            if !queued.isEmpty {
                let next = queued.removeFirst()
                lock.unlock()
                continuation.resume(with: next)
                return
            }
            reads.append(continuation)
            lock.unlock()
        }
    }
    func write(_ data: Data) async throws { lock.withLock { chunks.append(data) } }
    func close(_ error: Error?) {
        lock.lock()
        closed = true
        if writesAtFirstClose == nil { writesAtFirstClose = chunks.count }
        let waiting = reads
        reads.removeAll()
        lock.unlock()
        for continuation in waiting { continuation.resume(throwing: NSError(domain: "fake", code: 3)) }
    }
    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }
    /// How many writes had been made when the flow was first closed; nil while it is open.
    var writesBeforeClose: Int? { lock.withLock { writesAtFirstClose } }
    /// Written bytes de-framed into DNS messages.
    var replies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        var buffer = DNSStreamFrameBuffer()
        var out: [Data] = []
        for chunk in chunks { out += (try? buffer.append(chunk)) ?? [] }
        return out
    }
}

actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        let all = waiters
        waiters.removeAll()
        for waiter in all { waiter.resume() }
    }
}
