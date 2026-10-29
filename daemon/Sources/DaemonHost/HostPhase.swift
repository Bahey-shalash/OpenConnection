import Foundation

/// Where the host is in its life. Once a stop begins the host never starts again. `stopFailed` is a shutdown whose final checkpoint
/// failed: a later `stop()` runs it again.
enum HostPhase {
    case prepared
    case running
    /// A shutdown in progress, which every concurrent `stop()` joins.
    case stopping(id: UUID, task: Task<Void, any Error>)
    case stopFailed
    case stopped

    /// True from the first `stop()` on, whether or not the shutdown has finished.
    var hasBegunStopping: Bool {
        switch self {
        case .prepared, .running: false
        case .stopping, .stopFailed, .stopped: true
        }
    }
}
