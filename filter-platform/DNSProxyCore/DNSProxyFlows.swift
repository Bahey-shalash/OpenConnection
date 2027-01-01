import Clocks
import Foundation
import Synchronization

// Flow-level DNS proxy machinery, independent of NetworkExtension. The NE adapters in
// ../NEDNSFlowIO.swift implement these small I/O protocols; tests implement them with fakes.

public protocol DNSFlowIO: Sendable {
    /// Opens the flow (for NE: accept it with `open(withLocalFlowEndpoint:)`).
    func open() async throws
    /// Idempotent. Must make any pending `read` complete (normally by throwing).
    func close(_ error: Error?)
}
public protocol DNSDatagramIO: DNSFlowIO {
    associatedtype Peer: Sendable
    func read() async throws -> [(Data, Peer)]
    func write(_ data: Data, to peer: Peer) async throws
}
public protocol DNSStreamIO: DNSFlowIO {
    /// An empty result means the client finished sending.
    func read() async throws -> Data
    func write(_ data: Data) async throws
}

struct DNSProxyLimits: Equatable, Sendable {
    var maximumFlows = 512
    /// A program that opens more gets no answer for them. mDNSResponder asks for nearly everybody, so it must not run into this. It counts one
    /// process; `DNSProxyEngine` also keeps places free from a program that runs as several.
    var maximumFlowsPerProgram = 256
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

/// When a flow last carried a query or an answer, for its idle watch.
final class DNSFlowActivity: Sendable {
    private let clock: any WallClock
    private let last: Mutex<TimeInterval>
    init(clock: any WallClock) {
        self.clock = clock
        last = Mutex(clock.uptime())
    }
    func touch() { last.withLock { $0 = clock.uptime() } }
    func idleSeconds() -> TimeInterval { last.withLock { clock.uptime() - $0 } }
}

/// Owns every proxied flow's lifetime. Rejects new flows (returning false, which ends them: macOS
/// does not look the name up another way) when stopped or at the flow limit.
public final class DNSProxyEngine: Sendable {
    private struct State {
        var stopped = false
        var sessions: [UUID: Task<Void, Never>] = [:]
        /// Open flows by the audit token of their program; those without one count together.
        var flowsByProgram: [Data?: Int] = [:]
    }
    let handler: DNSQueryHandler
    let limits: DNSProxyLimits
    /// Times the idle watch of every flow; the handler's own clock times its queries.
    private let clock: any WallClock
    private let state = Mutex(State())
    init(handler: DNSQueryHandler, limits: DNSProxyLimits = DNSProxyLimits(), clock: any WallClock = SystemClock()) {
        self.handler = handler
        self.limits = limits
        self.clock = clock
    }

    var activeFlowCount: Int { state.withLock { $0.sessions.count } }

    @discardableResult public func acceptDatagramFlow<IO: DNSDatagramIO>(_ io: IO, appAuditToken: Data?, forLoginWindow: Bool = false) -> Bool {
        start(for: appAuditToken) { await self.runDatagram(io, token: appAuditToken, forLoginWindow: forLoginWindow) }
    }
    @discardableResult public func acceptStreamFlow<IO: DNSStreamIO>(_ io: IO, appAuditToken: Data?, forLoginWindow: Bool = false) -> Bool {
        start(for: appAuditToken) { await self.runStream(io, token: appAuditToken, forLoginWindow: forLoginWindow) }
    }
    /// Cancels every flow and waits until all are closed. New flows are rejected afterwards.
    public func stop() async {
        let tasks = markStopped()
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }
    /// Waits for currently active flows to end by themselves (tests, orderly shutdown).
    func waitForFlows() async {
        for task in currentSessions() { await task.value }
    }
    private func markStopped() -> [Task<Void, Never>] {
        state.withLock { state in
            state.stopped = true
            return Array(state.sessions.values)
        }
    }
    private func currentSessions() -> [Task<Void, Never>] { state.withLock { Array($0.sessions.values) } }

    private func start(for program: Data?, _ body: @escaping @Sendable () async -> Void) -> Bool {
        state.withLock { state in
            let open = state.flowsByProgram[program] ?? 0
            // Nobody may hold more than is still free. The more processes a program fills, the less each new one gets, so that the last places
            // go to those that hold few.
            let free = limits.maximumFlows - state.sessions.count
            guard !state.stopped, free > 0, open <= free, open < limits.maximumFlowsPerProgram else { return false }
            let id = UUID()
            state.flowsByProgram[program] = open + 1
            state.sessions[id] = Task { [weak self] in
                await body()
                self?.finished(id, of: program)
            }
            return true
        }
    }
    private func finished(_ id: UUID, of program: Data?) {
        state.withLock { state in
            state.sessions.removeValue(forKey: id)
            let left = (state.flowsByProgram[program] ?? 1) - 1
            state.flowsByProgram[program] = left > 0 ? left : nil
        }
    }

    private func watchIdle(_ activity: DNSFlowActivity, close: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        let timeout = limits.idleTimeout
        return Task { [clock] in
            while !Task.isCancelled {
                let left = timeout - activity.idleSeconds()
                if left <= 0 { return close() }
                // At least a moment: what is left can be too little for the clock to move on.
                try? await clock.sleep(for: max(0.01, left))
            }
        }
    }

    // MARK: UDP

    private func runDatagram<IO: DNSDatagramIO>(_ io: IO, token: Data?, forLoginWindow: Bool) async {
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
            // A discarding group: a flow can stay open for days, and an ordinary group keeps every finished task until it ends.
            await withDiscardingTaskGroup { group in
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
                            guard let reply = await handler.handle(datagram, channel: .datagram, appAuditToken: token, forLoginWindow: forLoginWindow)
                            else {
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

    private func runStream<IO: DNSStreamIO>(_ io: IO, token: Data?, forLoginWindow: Bool) async {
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
            await withDiscardingTaskGroup { group in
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
                            if let reply = await handler.handle(frame, channel: .stream, appAuditToken: token, forLoginWindow: forLoginWindow),
                                let framed = DNSStreamFrameBuffer.encode(reply)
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
                if !finishedCleanly {
                    group.cancelAll()
                    io.close(nil)
                }
            }
            io.close(nil)
            watcher.cancel()
        } onCancel: {
            io.close(nil)
        }
    }
}
