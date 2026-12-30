import Synchronization

/// The recorder's jobs in arrival order. A lock rather than actor state, so `decisionMade` can enqueue from inside the coordinator without
/// waiting for the recorder.
final class TrafficJobQueue: Sendable {
    typealias Job = TrafficRecorder.Job
    /// What a job means for the recorder.
    enum Arrival {
        /// The first job since the queue was emptied: somebody has to come for it.
        case first
        case queued
        /// Enough jobs for a batch: they are written now.
        case batchIsFull
        case dropped
    }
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

    /// The switch and the forgotten rules are never dropped: they come from a person.
    func push(_ job: Job) -> Arrival {
        state.withLock { state in
            if state.jobs.count >= limit, job.isAboutConnections {
                state.dropped += 1
                return .dropped
            }
            state.jobs.append(job)
            if state.jobs.count == batch { return .batchIsFull }
            return state.jobs.count == 1 ? .first : .queued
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
