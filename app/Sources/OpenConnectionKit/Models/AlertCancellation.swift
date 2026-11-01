import AgentClient
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Which alerts' processes ended, and cancelling attempts: through the service when it offers that, else only here.
@MainActor @Observable public final class AlertCancellation {
    /// What a cancel did. The status text, and whether attempts left the queue.
    struct Outcome {
        let status: String
        let queueChanged: Bool
    }
    public private(set) var terminated: Set<String> = []
    private let context: AlertContext
    private let queue: AlertQueue
    init(context: AlertContext, queue: AlertQueue) {
        self.context = context
        self.queue = queue
    }

    private func key(_ r: AlertRequest) -> String { r.processInstanceID ?? r.processPath }
    /// Called when the OS reports that a process exited (instance identifier when known, else its path).
    public func processDidTerminate(_ identifier: String) { terminated.insert(identifier) }
    /// True when the service says the process ended, or the app was told so locally.
    public func isTerminated(_ r: AlertRequest) -> Bool { r.processEnded == true || (r.processEnded == nil && terminated.contains(key(r))) }
    public var hasEnded: Bool { queue.pending.contains { isTerminated($0) } }
    /// Other pending attempts from the same (terminated) process.
    public func siblings(of r: AlertRequest) -> [AlertRequest] { queue.pending.filter { $0.id != r.id && key($0) == key(r) } }

    /// Drops the attempt here, and with `all` every other pending attempt of that process. The service's own expiry denies them.
    func cancelLocally(_ request: AlertRequest, all: Bool) -> Outcome {
        let others = all ? siblings(of: request).map(\.id) : []
        let drop = Set([request.id] + others)
        queue.remove(drop)
        let status =
            drop.count > 1 ? "Cancelled \(drop.count) connection attempts by \(request.processName)." : "Cancelled the attempt by \(request.processName)."
        return Outcome(status: status, queueChanged: true)
    }
    /// Cancels through the service when it offers that (it checks itself that the process ended), else locally.
    func cancel(_ request: AlertRequest, all: Bool) async -> Outcome {
        guard let source = context.source, await source.cancelsViaService(request) else { return cancelLocally(request, all: all) }
        do {
            let tokens = Set(try await source.cancel(request, includeOthers: all))
            let name = request.processName
            queue.remove(tokens)
            let status = tokens.count > 1 ? "Cancelled \(tokens.count) connection attempts by \(name)." : "Cancelled the attempt by \(name)."
            return Outcome(status: status, queueChanged: true)
        } catch { return Outcome(status: Self.describe(error), queueChanged: false) }
    }
    /// Cancels every attempt whose process has ended.
    func cancelAllEnded() async -> Outcome {
        if let source = context.source, let request = queue.current, await source.cancelsViaService(request) {
            do {
                let tokens = Set(try await source.cancelAllEnded())
                queue.remove(tokens)
                return Outcome(status: "Cancelled \(tokens.count) attempt(s) of ended processes.", queueChanged: true)
            } catch { return Outcome(status: Self.describe(error), queueChanged: false) }
        }
        let ended = queue.pending.filter { isTerminated($0) }.map(\.id)
        queue.remove(ended)
        return Outcome(status: "Cancelled \(ended.count) attempt(s) of ended processes.", queueChanged: true)
    }
    static func describe(_ error: any Error) -> String {
        if case AgentClientError.service(let reply) = error {
            switch reply {
            case _ where reply.failure == .processRunning:
                return "The service says this process is still running, so its attempt cannot be cancelled."
            case .unauthorized: return "The service refused to cancel this attempt."
            default: return "The service did not cancel the attempt (\(reply.wire))."
            }
        }
        return "Could not cancel: \(error)"
    }
}
