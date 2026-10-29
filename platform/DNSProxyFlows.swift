import Clocks
import Foundation

// Flow-level DNS proxy machinery, independent of NetworkExtension. The NE adapters in
// DNSProxyProvider.swift implement these small I/O protocols; tests implement them with fakes.

protocol DNSFlowIO: Sendable {
    /// Opens the flow (for NE: accept it with `open(withLocalFlowEndpoint:)`).
    func open() async throws
    /// Idempotent. Must make any pending `read` complete (normally by throwing).
    func close(_ error: Error?)
}
protocol DNSDatagramIO: DNSFlowIO {
    associatedtype Peer: Sendable
    func read() async throws -> [(Data, Peer)]
    func write(_ data: Data, to peer: Peer) async throws
}
protocol DNSStreamIO: DNSFlowIO {
    /// An empty result means the client finished sending.
    func read() async throws -> Data
    func write(_ data: Data) async throws
}

struct DNSProxyLimits: Equatable, Sendable {
    var maximumFlows = 256
    var maximumQueriesInFlightPerFlow = 32
    var idleTimeout: TimeInterval = 30
}

/// Mutual exclusion for one-write-at-a-time flow APIs, usable across suspension points.
actor DNSAsyncMutex {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func lock() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }
    func unlock() {
        if waiters.isEmpty { locked = false } else { waiters.removeFirst().resume() }
    }
}
extension DNSAsyncMutex {
    func withLock(_ operation: () async -> Void) async {
        await lock()
        await operation()
        unlock()
    }
}

actor DNSInFlightLimiter {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { available = limit }
    func tryAcquire() -> Bool {
        if available > 0 {
            available -= 1
            return true
        }
        return false
    }
    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() { if waiters.isEmpty { available += 1 } else { waiters.removeFirst().resume() } }
}

final class DNSFlowActivity: @unchecked Sendable {
    private let clock: any WallClock
    private let lock = NSLock()
    private var last: TimeInterval
    init(clock: any WallClock) {
        self.clock = clock
        last = clock.uptime()
    }
    func touch() {
        lock.lock()
        last = clock.uptime()
        lock.unlock()
    }
    func idleSeconds() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return clock.uptime() - last
    }
}

/// Owns every proxied flow's lifetime. Rejects new flows (returning false, so the OS handles them
/// normally) when stopped or at the flow limit.
final class DNSProxyEngine: @unchecked Sendable {
    let handler: DNSQueryHandler
    let limits: DNSProxyLimits
    /// Times the idle watch of every flow; the handler's own clock times its queries.
    private let clock: any WallClock
    private let lock = NSLock()
    private var stopped = false
    private var sessions: [UUID: Task<Void, Never>] = [:]
    init(handler: DNSQueryHandler, limits: DNSProxyLimits = DNSProxyLimits(), clock: any WallClock = SystemClock()) {
        self.handler = handler
        self.limits = limits
        self.clock = clock
    }

    var activeFlowCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.count
    }

    @discardableResult func acceptDatagramFlow<IO: DNSDatagramIO>(_ io: IO, appAuditToken: Data?) -> Bool {
        start { await self.runDatagram(io, token: appAuditToken) }
    }
    @discardableResult func acceptStreamFlow<IO: DNSStreamIO>(_ io: IO, appAuditToken: Data?) -> Bool {
        start { await self.runStream(io, token: appAuditToken) }
    }
    /// Cancels every flow and waits until all are closed. New flows are rejected afterwards.
    func stop() async {
        let tasks = markStopped()
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }
    /// Waits for currently active flows to end by themselves (tests, orderly shutdown).
    func waitForFlows() async {
        for task in currentSessions() { await task.value }
    }
    private func markStopped() -> [Task<Void, Never>] {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        return Array(sessions.values)
    }
    private func currentSessions() -> [Task<Void, Never>] {
        lock.lock()
        defer { lock.unlock() }
        return Array(sessions.values)
    }

    private func start(_ body: @escaping @Sendable () async -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, sessions.count < limits.maximumFlows else { return false }
        let id = UUID()
        sessions[id] = Task { [weak self] in
            await body()
            self?.finished(id)
        }
        return true
    }
    private func finished(_ id: UUID) {
        lock.lock()
        sessions.removeValue(forKey: id)
        lock.unlock()
    }

    private func watchIdle(_ activity: DNSFlowActivity, close: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        let timeout = limits.idleTimeout
        let step = max(0.01, min(1, timeout / 4))
        return Task { [clock] in
            while !Task.isCancelled {
                try? await clock.sleep(for: step)
                if Task.isCancelled { return }
                if activity.idleSeconds() >= timeout {
                    close()
                    return
                }
            }
        }
    }

    // MARK: UDP

    private func runDatagram<IO: DNSDatagramIO>(_ io: IO, token: Data?) async {
        await withTaskCancellationHandler {
            do { try await io.open() } catch {
                io.close(error)
                return
            }
            let activity = DNSFlowActivity(clock: clock)
            let writer = DNSAsyncMutex()
            let limiter = DNSInFlightLimiter(limit: limits.maximumQueriesInFlightPerFlow)
            let watcher = watchIdle(activity) { io.close(nil) }
            let handler = self.handler
            await withTaskGroup(of: Void.self) { group in
                var emptyReads = 0
                while !Task.isCancelled {
                    let batch: [(Data, IO.Peer)]
                    do { batch = try await io.read() } catch { break }
                    if batch.isEmpty {
                        emptyReads += 1
                        if emptyReads > 3 { break }
                        continue
                    }
                    emptyReads = 0
                    activity.touch()
                    for (datagram, peer) in batch {
                        // UDP has no backpressure: excess queries are dropped and the client retries.
                        guard await limiter.tryAcquire() else {
                            handler.statistics.update { $0.overloaded += 1 }
                            continue
                        }
                        group.addTask {
                            guard let reply = await handler.handle(datagram, channel: .datagram, appAuditToken: token) else {
                                await limiter.release()
                                return
                            }
                            await writer.withLock { try? await io.write(reply, to: peer) }
                            activity.touch()
                            await limiter.release()
                        }
                    }
                }
                io.close(nil)
                group.cancelAll()
            }
            watcher.cancel()
        } onCancel: {
            io.close(nil)
        }
    }

    // MARK: TCP

    private func runStream<IO: DNSStreamIO>(_ io: IO, token: Data?) async {
        await withTaskCancellationHandler {
            do { try await io.open() } catch {
                io.close(error)
                return
            }
            let activity = DNSFlowActivity(clock: clock)
            let writer = DNSAsyncMutex()
            let limiter = DNSInFlightLimiter(limit: limits.maximumQueriesInFlightPerFlow)
            let watcher = watchIdle(activity) { io.close(nil) }
            let handler = self.handler
            await withTaskGroup(of: Void.self) { group in
                var buffer = DNSStreamFrameBuffer()
                var finishedCleanly = false
                reading: while !Task.isCancelled {
                    let chunk: Data
                    do { chunk = try await io.read() } catch { break }
                    if chunk.isEmpty {
                        finishedCleanly = true
                        break
                    }
                    activity.touch()
                    let frames: [Data]
                    do { frames = try buffer.append(chunk) } catch {
                        handler.statistics.update { $0.malformedStreams += 1 }
                        io.close(error)
                        break reading
                    }
                    for frame in frames {
                        // TCP applies backpressure: stop reading until an in-flight slot frees up.
                        await limiter.acquire()
                        group.addTask {
                            if let reply = await handler.handle(frame, channel: .stream, appAuditToken: token), let framed = DNSStreamFrameBuffer.encode(reply)
                            {
                                await writer.withLock { try? await io.write(framed) }
                                activity.touch()
                            }
                            await limiter.release()
                        }
                    }
                }
                // After a clean end of the client's stream, let answers already in flight complete
                // (each is bounded by the upstream query timeout); otherwise abandon them.
                if finishedCleanly { await group.waitForAll() } else { group.cancelAll() }
                io.close(nil)
            }
            watcher.cancel()
        } onCancel: {
            io.close(nil)
        }
    }
}
