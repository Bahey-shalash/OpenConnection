import FileSystemPort
import Foundation

/// What a failed file operation says in a notice. The file-system port's errors are not `LocalizedError`, so their own description would
/// read as "FileSystemError error 1"; this gives the same sentence the system gives for the underlying problem.
func fileFailureText(_ error: any Error) -> String {
    guard let failure = error as? FileSystemError else { return error.localizedDescription }
    switch failure {
    case .notFound: return String(cString: strerror(ENOENT))
    case .permissionDenied: return String(cString: strerror(EACCES))
    case .unsupported(let what): return what
    case .io(_, let code): return String(cString: strerror(code))
    }
}
