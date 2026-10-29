import Foundation
import PolicyCore
import PolicyWire

// The service's side of `ServiceReplyError`: its own errors become the codes of the wire contract.

extension ServiceReplyError {
    /// Maps any error thrown inside the service to a reply string. Unknown errors reveal nothing.
    public static func wire(for error: any Error) -> String {
        switch error {
        case let reply as ServiceReplyError: return reply.wire
        case let service as ServiceError:
            switch service {
            case .stopped: return ServiceReplyError.stopped.wire
            case .unauthorized, .flowIdentityConflict: return ServiceReplyError.unauthorized.wire
            case .stalePrompt: return ServiceReplyError.stalePrompt.wire
            case .invalidResponse: return ServiceReplyError.invalid("Invalid response").wire
            case .promptLimit: return ServiceReplyError.invalid("Prompt limit reached").wire
            case .revisionConflict(let current): return ServiceReplyError.revisionConflict(current: current).wire
            case .invalidConfiguration(let message): return ServiceReplyError.invalid(message).wire
            case .storageFailure: return ServiceReplyError.storageFailure.wire
            case .processStillRunning: return ServiceReplyError.refused(.processRunning).wire
            case .identityChangePending: return ServiceReplyError.refused(.identityChangePending).wire
            case .statisticsUnavailable(let rollback):
                return ServiceReplyError.refused(rollback ? .statisticsRollbackDetected : .statisticsUnavailable).wire
            }
        case let policy as PolicyError: return ServiceReplyError.invalid(policy.description).wire
        case is DecodingError: return ServiceReplyError.invalid("Malformed request").wire
        default: return ServiceReplyError.storageFailure.wire
        }
    }
}
