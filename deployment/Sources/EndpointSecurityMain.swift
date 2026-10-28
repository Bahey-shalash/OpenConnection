import Foundation
import Darwin

/// Entry point of the Endpoint Security system extension. Starts the client and then serves dispatch. If the client cannot start (no
/// entitlement, no approval, not root) the process says why on stderr and exits non-zero, so the system does not keep a silent extension.
/// Nothing here runs unless macOS launches the activated extension; no signed build exists in this repository.
@main enum OpenConnectionEndpointSecurityMain {
    static func main() {
        do {
            let runtime = try EndpointSecurityRuntime.fromBundle()
            try runtime.start()
            withExtendedLifetime(runtime) { dispatchMain() }
        } catch {
            FileHandle.standardError.write(Data("OpenConnection Endpoint Security extension could not start: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}
