import Foundation

/// May this bundle replace the running app? The one place that decides (SRP-UPD-01). `UpdateController` asks it at stage time, before the
/// swap of an install and after it, and for a rollback; nothing else in the package states one of these rules.
///
/// The rules, in the order they are checked:
/// 1. An update is the bundle the signed feed offered: same build and version as the item.
/// 2. An update has a higher build than the running app. A restore is a deliberate step back and has no ordering rule.
/// 3. The bundle is this app: the bundle identifier of the running one.
/// 4. The code signature is valid, and the Team ID is the running app's (the `BundleVerifier` port).
struct BundleAdmission {
    /// Why the bundle is being admitted. The ordering rules depend on it.
    enum Purpose {
        /// A downloaded update the signed feed offered as `item`.
        case update(AppcastItem)
        /// The kept previous version put back by "Go back".
        case restore
    }

    let runningApp: URL
    let currentBuild: Int
    let verifier: any BundleVerifier

    /// The ordering rule for an offered build, also used to choose among feed items before anything is downloaded.
    func isUpgrade(build: Int) -> Bool { build > currentBuild }

    func requireUpgrade(build: Int) throws {
        guard isUpgrade(build: build) else { throw UpdateError.downgradeRefused(current: currentBuild, offered: build) }
    }

    /// Returns what the bundle says it is. Throws the `UpdateError` of the first rule it breaks.
    @discardableResult
    func admit(_ bundle: URL, as purpose: Purpose) throws -> BundleInfo {
        let info = try BundleInfo.read(from: bundle)
        if case .update(let item) = purpose {
            guard info.build == item.build, Version(info.version) == item.version else {
                throw UpdateError.bundleMismatch("bundle is \(info.version) (\(info.build)), feed says \(item.version) (\(item.build))")
            }
            try requireUpgrade(build: info.build)
        }
        let running = try BundleInfo.read(from: runningApp)
        guard info.identifier == running.identifier else {
            throw UpdateError.bundleMismatch("identifier \(info.identifier) is not \(running.identifier)")
        }
        try verifier.verify(candidate: bundle, runningApp: runningApp)
        return info
    }
}
