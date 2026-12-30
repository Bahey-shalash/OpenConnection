import Darwin
import Dispatch
import Foundation

/// Watches a file and every folder above it for a change, through the kernel: it costs nothing until something changes. A folder changes when
/// an entry comes, goes or is replaced. It does not follow what took a watched file's place: after a change, make a new one.
final class PathWatch: Sendable {
    private let source: any DispatchSourceRead

    /// Watches what is there now, from the root down to the first part that is missing. nil when the kernel gives no watch.
    /// - Parameter top: the first folder to watch, for tests, whose folders lie among busy ones.
    /// - Parameter onChange: called at least once after a change, on a queue of this class.
    init?(_ url: URL, below top: String = "/", onChange: @escaping @Sendable () -> Void) {
        let queue = kqueue()
        guard queue >= 0 else { return nil }
        var watched: [Int32] = []
        var path = ""
        // From the root down: whatever appears below the last watched folder changes that folder.
        for part in url.standardizedFileURL.pathComponents {
            path = part == "/" ? "/" : (path as NSString).appendingPathComponent(part)
            guard path.hasPrefix(top) else { continue }
            // For events only, so that a volume can still be ejected.
            let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
            guard descriptor >= 0 else { break }
            let changes = UInt32(NOTE_DELETE | NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_RENAME | NOTE_REVOKE)
            var event = kevent(
                ident: UInt(descriptor), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR), fflags: changes, data: 0, udata: nil)
            guard kevent(queue, &event, 1, nil, 0, nil) == 0 else {
                close(descriptor)
                break
            }
            watched.append(descriptor)
        }
        guard !watched.isEmpty else {
            close(queue)
            return nil
        }
        // The kernel queue takes the registrations at once, and a source reads it whenever it starts: a change in between is not missed.
        source = DispatchSource.makeReadSource(fileDescriptor: queue, queue: .global(qos: .utility))
        source.setEventHandler {
            var event = kevent()
            var now = timespec()
            while kevent(queue, nil, 0, &event, 1, &now) > 0 {}
            onChange()
        }
        source.setCancelHandler { [watched] in
            for descriptor in watched { close(descriptor) }
            close(queue)
        }
        source.activate()
    }
    deinit { source.cancel() }
}
