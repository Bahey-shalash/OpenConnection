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
    /// Never for a late question: its answer is about the next time the program runs.
    public func isTerminated(_ r: AlertRequest) -> Bool { !r.isLate && (r.processEnded == true || (r.processEnded == nil && terminated.contains(key(r)))) }
    public var hasEnded: Bool { queue.pending.contains { isTerminated($0) } }
    /// Other pending attempts from the same (terminated) process.
    public func siblings(of r: AlertRequest) -> [AlertRequest] { queue.pending.filter { $0.id != r.id && key($0) == key(r) } }

    /// Drops the attempt here, and with `all` every other pending attempt of that process. The service's own expiry denies them.
    func cancelLocally(_ request: AlertRequest, all: Bool) -> Outcome {
        let others = all ? siblings(of: request).map(\.id) : []
        let drop = Set([request.id] + others)
        queue.remove(drop)
        let status = Self.cancelledText(count: drop.count, process: request.processName)
        return Outcome(status: status, queueChanged: true)
    }
    /// Cancels through the service when it offers that (it checks itself that the process ended), else locally.
    func cancel(_ request: AlertRequest, all: Bool) async -> Outcome {
        guard let source = context.source, await source.cancelsViaService(request) else { return cancelLocally(request, all: all) }
        do {
            let tokens = Set(try await source.cancel(request, includeOthers: all))
            let name = request.processName
            queue.remove(tokens)
            let status = Self.cancelledText(count: tokens.count, process: name)
            return Outcome(status: status, queueChanged: true)
        } catch { return Outcome(status: Self.describe(error), queueChanged: false) }
    }
    /// Cancels every attempt whose process has ended.
    func cancelAllEnded() async -> Outcome {
        if let source = context.source, let request = queue.current, await source.cancelsViaService(request) {
            do {
                let tokens = Set(try await source.cancelAllEnded())
                queue.remove(tokens)
                return Outcome(status: tr("Cancelled %lld questions of apps that quit.", count: tokens.count), queueChanged: true)
            } catch { return Outcome(status: Self.describe(error), queueChanged: false) }
        }
        let ended = queue.pending.filter { isTerminated($0) }.map(\.id)
        queue.remove(ended)
        return Outcome(status: tr("Cancelled %lld questions of apps that quit.", count: ended.count), queueChanged: true)
    }
    /// What the status line says after cancelling: one attempt, or several of the same process.
    static func cancelledText(count: Int, process: String) -> String {
        count > 1 ? tr("Cancelled %lld connection attempts by %@.", count: count, process) : tr("Cancelled the attempt by %@.", process)
    }
    static func describe(_ error: any Error) -> String {
        if case AgentClientError.service(let reply) = error {
            switch reply {
            case _ where reply.failure == .processRunning:
                return tr("This app is still running, so its question cannot be cancelled.")
            case .unauthorized: return tr("The service refused to cancel this attempt.")
            default: return tr("The question could not be cancelled. %@", ServiceText.describe(reply))
            }
        }
        return tr("The question could not be cancelled. %@", errorText(error))
    }
}
