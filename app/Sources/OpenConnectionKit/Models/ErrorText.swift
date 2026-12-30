import AgentClient
import Darwin
import FileSystemPort
import Foundation
import OpenConnectionUpdater
import PolicyCore
import PolicyWire

/// What a person reads when something failed: one or two sentences that say what happened. Every page and the parts that install
/// OpenConnection use it, so no internal name ("timedOut", "AgentClientError error 2") reaches the screen. The sentences stand on their own; a
/// caller that has more to say puts its sentence before or after.
public func errorText(_ error: any Error) -> String {
    switch error {
    case let failure as AgentClientError: serviceErrorText(failure)
    case is PeerPinError: serviceErrorText(.invalidConfiguration)
    case let failure as FileSystemError: fileErrorText(failure)
    case let failure as UpdateError: updateErrorText(failure)
    case PolicyError.invalid(let why): tr("This was not accepted, because part of it is not valid. (%@)", why)
    case is DecodingError, is EncodingError: tr("The data is damaged, or it is not the kind OpenConnection expects here.")
    case is CancellationError: tr("This was cancelled.")
    default: systemErrorText(error)
    }
}

private func serviceErrorText(_ failure: AgentClientError) -> String {
    switch failure {
    case .service(let reply): ServiceText.describe(reply)
    case .remote(let message): message
    case .disconnected, .interrupted: tr("The background service is not answering.")
    case .timedOut: tr("The background service took too long to answer.")
    case .invalidConfiguration: tr("The connection details of the background service are not valid.")
    case .oversizedRequest: tr("The lists are too long to change in one step. Split them into several files.")
    case .unauthorizedReply: tr("The program that answered is not OpenConnection's background service, so its answer was ignored.")
    case .malformedReply, .oversizedReply, .invalidAction:
        tr("The app and the background service do not understand each other. This can happen during an update. Quit and reopen OpenConnection.")
    }
}

private func fileErrorText(_ failure: FileSystemError) -> String {
    switch failure {
    case .notFound: tr("The file is not there.")
    case .permissionDenied: tr("macOS does not let OpenConnection use this file.")
    case .unsupported(let what): tr("This disk cannot do what is needed. (%@)", what)
    case .io(_, ENOSPC): tr("The disk is full.")
    case .io(_, EROFS): tr("The disk can only be read, not written.")
    case .io(_, let code): tr("The file could not be read or written. (%@)", String(cString: strerror(code)))
    }
}

private func updateErrorText(_ failure: UpdateError) -> String {
    switch failure {
    case .network, .httpStatus: tr("The update server could not be reached. Try again later.")
    case .downgradeRefused: tr("The version on offer is older than this one, so it was not installed.")
    case .installFailed(let why): tr("The update could not be installed. (%@)", why)
    case .rolledBack(let why): tr("The update could not be installed, so the version you had was put back. (%@)", why)
    case .noPreviousVersion: tr("No earlier version is kept on this Mac.")
    case .preferencesUnreadable, .preferencesUnwritable: tr("The update settings could not be read or saved, so nothing was updated. (%@)", failure.description)
    default: tr("The update could not be confirmed as a genuine one, so nothing was installed. (%@)", failure.description)
    }
}

/// Errors of macOS, and our own that carry their sentence with them.
private func systemErrorText(_ error: any Error) -> String {
    if type(of: error) is NSError.Type || error is CocoaError || error is URLError || error is POSIXError {
        let system = error as NSError
        return installErrorText(domain: system.domain, code: system.code) ?? system.localizedDescription
    }
    // OSSystemExtensionError, NEFilterManagerError and the like are Swift types over an NSError.
    let bridged = error as NSError
    if let text = installErrorText(domain: bridged.domain, code: bridged.code) { return text }
    if let sentence = (error as? any LocalizedError)?.errorDescription { return sentence }
    // Asked of the type: `error as?` would also succeed for a type without words of its own, which Swift can turn into an NSError.
    if type(of: error) is any CustomStringConvertible.Type { return String(describing: error) }
    return tr("Something went wrong inside OpenConnection. (%@)", String(describing: error))
}

/// Why macOS did not add, change or remove one of OpenConnection's parts. macOS itself gives only a number for these. The numbers are those of
/// `OSSystemExtensionError.Code`, `NEFilterManagerError` and `NEDNSProxyManagerError`; nil for one with no words of its own here.
private func installErrorText(domain: String, code: Int) -> String? {
    switch (domain, code) {
    case ("OSSystemExtensionErrorDomain", 13): tr("macOS needs an administrator's permission for this, and it was not given.")
    case ("OSSystemExtensionErrorDomain", 11), ("OSSystemExtensionErrorDomain", 12): tr("This was cancelled before macOS finished it. Try again.")
    case ("OSSystemExtensionErrorDomain", 10): tr("A rule of this Mac's administrator does not allow it.")
    case ("OSSystemExtensionErrorDomain", 3): tr("OpenConnection has to be in the Applications folder for this. Move it there and try again.")
    case ("OSSystemExtensionErrorDomain", 4): tr("macOS did not find this part.")
    case ("OSSystemExtensionErrorDomain", 2), ("OSSystemExtensionErrorDomain", 5...9):
        tr("macOS does not accept this copy of OpenConnection. Install it again from a fresh download. (%@)", "\(domain) \(code)")
    case ("NEFilterErrorDomain", 5): tr("macOS needs your permission for this, and it was not given. Choose Allow when macOS asks.")
    case ("NEFilterErrorDomain", 2...3), ("NEDNSProxyErrorDomain", 2...3): tr("The network settings of this Mac changed at the same moment. Try again.")
    case ("NEFilterErrorDomain", 4), ("NEDNSProxyErrorDomain", 4): tr("macOS did not let OpenConnection remove its network settings.")
    default: nil
    }
}
