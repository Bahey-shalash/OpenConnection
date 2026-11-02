import CryptoKit
import Foundation
import PolicyCore

@testable import DaemonHost

/// Thread-safe counter for tests whose code under test calls back from another task.
final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    @discardableResult func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
    var count: Int { lock.withLock { value } }
}

/// Thread-safe list of what a callback was given.
final class ValueRecorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
}

/// A read refusal as the data-protected stores answer before the first unlock: Cocoa "no permission" over a POSIX `EPERM`.
func permissionRefusal() -> NSError {
    NSError(
        domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError,
        userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
}

/// A key provider that is refused (EPERM, as before the first unlock) for the first `failures` calls.
struct LockedThenReadableKeys: ConfigurationKeyProvider {
    let failures: Int
    let calls: CallCounter
    func key(for identifier: String) throws -> SymmetricKey {
        if calls.next() <= failures { throw permissionRefusal() }
        return SymmetricKey(data: Data(repeating: 7, count: 32))
    }
}
