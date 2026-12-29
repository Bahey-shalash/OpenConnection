import Darwin
import Foundation
import PolicyWire

/// macOS's own memory of looked-up names. Rules for a site need the lookup that gave its address, and the service keeps those lookups in
/// memory only. A program that gets an address from macOS's memory after the service started would connect to an address without a name, and an
/// allowed site would be refused until macOS asks again. So macOS is made to ask again.
public struct SystemNameCache: Sendable {
    static let resolverPath = "/usr/sbin/mDNSResponder"
    private let processes: @Sendable () -> [pid_t]
    private let path: @Sendable (pid_t) -> String?
    private let signal: @Sendable (pid_t) -> Bool

    init(processes: @escaping @Sendable () -> [pid_t], path: @escaping @Sendable (pid_t) -> String?, signal: @escaping @Sendable (pid_t) -> Bool) {
        self.processes = processes
        self.path = path
        self.signal = signal
    }

    /// SIGHUP to `mDNSResponder` is what Apple documents for emptying the cache. It needs root and interrupts nothing.
    public static let live = SystemNameCache(processes: runningProcesses, path: executablePath, signal: { kill($0, SIGHUP) == 0 })

    /// Empties it; false when the resolver was not found or could not be told.
    @discardableResult
    public func forget() -> Bool {
        let resolvers = processes().filter { path($0) == Self.resolverPath }
        let told = !resolvers.isEmpty && resolvers.allSatisfy(signal)
        if told {
            Log.info(.dns, "macOS's name cache was emptied")
        } else {
            Log.error(.dns, "macOS's name cache could not be emptied: allowed sites may be refused until their old lookups expire")
        }
        return told
    }

    static func runningProcesses() -> [pid_t] {
        // Room for processes that start between the two calls.
        var identifiers = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let found = proc_listallpids(&identifiers, Int32(identifiers.count * MemoryLayout<pid_t>.stride))
        return Array(identifiers.prefix(Int(max(0, found))))
    }
    static func executablePath(_ process: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(process, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
