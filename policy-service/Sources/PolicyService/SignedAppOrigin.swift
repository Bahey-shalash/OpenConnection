import PolicyWire
import Security

/// Only the signed app is a direct client. The command line tool counts as a terminal client whoever starts it: any program of the user can
/// start it, and without this one that is no terminal could use it to write itself a rule.
///
/// The process is looked up by its number when it connects. Should the number have passed to another process by then, that one is not the app
/// and gets the narrower class.
public struct SignedAppOriginClassifier: ClientOriginClassifying {
    private let app: PeerCodePin
    private let ancestry: any ClientOriginClassifying
    public init(app: PeerCodePin, ancestry: any ClientOriginClassifying = ProcessAncestryClassifier()) {
        self.app = app
        self.ancestry = ancestry
    }
    public func origin(ofProcess pid: Int32) -> ClientOrigin {
        let origin = ancestry.origin(ofProcess: pid)
        return origin == .direct && !isApp(pid) ? .terminal : origin
    }
    private func isApp(_ pid: Int32) -> Bool {
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, SecCSFlags(), &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(app.requirement as CFString, SecCSFlags(), &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
    }
}
