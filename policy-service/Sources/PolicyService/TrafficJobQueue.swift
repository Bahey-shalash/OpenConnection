import Synchronization

/// The recorder's jobs in arrival order. A lock rather than actor state, so `decisionMade` can enqueue from inside the coordinator without
/// waiting for the recorder.
final class TrafficJobQueue: Sendable {
    typealias Job = TrafficRecorder.Job
    private struct State {
        var jobs: [Job] = []
        var dropped = 0
    }
    private let state = Mutex(State())
    private let limit: Int
    private let batch: Int

    /// - Parameters:
    ///   - limit: queued jobs, past which jobs about connections are dropped: a store that cannot keep up must not take the memory.
    ///   - batch: this many queued jobs are written without waiting for the tick.
    init(limit: Int = 50_000, batch: Int = TrafficRecorder.batchLimit) {
        self.limit = limit
        self.batch = batch
    }

    /// Returns whether the jobs should be written now. The switch and the forgotten rules are never dropped: they come from a person.
    func push(_ job: Job) -> Bool {
        state.withLock { state in
            if state.jobs.count >= limit, job.isAboutConnections {
                state.dropped += 1
                return false
            }
            state.jobs.append(job)
            return state.jobs.count == batch
        }
    }
    func takeAll() -> [Job] {
        state.withLock { state in
            defer { state.jobs = [] }
            return state.jobs
        }
    }
    var isEmpty: Bool { state.withLock { $0.jobs.isEmpty } }
    /// Jobs a full queue turned away.
    var dropped: Int { state.withLock { $0.dropped } }
}
