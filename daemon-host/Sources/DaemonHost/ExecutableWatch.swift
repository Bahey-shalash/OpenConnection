import Clocks
import FileSystemPort
import Foundation

/// Tells once when the running program's file has been replaced, as an update of the app does. macOS goes on running the old program until
/// the process ends, so without this an updated service would start working only after a restart of the Mac.
public final class ExecutableWatch: Sendable {
    /// Calls its handler when something changed at the path or above it, for as long as the returned object lives; nil when it cannot.
    typealias Watcher = @Sendable (URL, @escaping @Sendable () -> Void) -> (any Sendable)?

    /// How long after a new file was found it has to be the same one to count, and how often the file is looked at when nothing can tell of a
    /// change. One look reads its attributes, nothing else.
    static let interval: TimeInterval = 30
    /// How often it is looked at anyway, should a change ever go untold.
    static let longestRest: TimeInterval = 300
    /// A change seldom comes alone: what follows within this time is looked at once.
    static let pause: TimeInterval = 1

    private let executable: URL
    private let fileSystem: any FileSystem
    private let clock: any WallClock
    private let watcher: Watcher
    private let loop: ScheduledLoop

    public convenience init(executable: URL, fileSystem: any FileSystem, clock: any WallClock) {
        self.init(executable: executable, fileSystem: fileSystem, clock: clock) { PathWatch($0, onChange: $1) }
    }
    init(executable: URL, fileSystem: any FileSystem, clock: any WallClock, watcher: @escaping Watcher) {
        self.executable = executable
        self.fileSystem = fileSystem
        self.clock = clock
        self.watcher = watcher
        loop = ScheduledLoop(clock: clock)
    }

    /// Starts watching; `onReplaced` is called at most once. A missing file is not a replacement: the service goes on protecting. A new file
    /// counts when two looks in a row find the same one, so a copy in progress is not started.
    public func start(onReplaced: @escaping @Sendable () -> Void) {
        guard let original = try? fileSystem.attributes(executable) else { return }
        loop.start { [self] in
            while !Task.isCancelled {
                // The watch begins before the look, so a change after the look ends the rest.
                let watch = watcher(executable) { [loop] in loop.wake() }
                let found = look()
                if let found, found != original {
                    if await isSettled(found) { return onReplaced() }
                } else if await loop.sleep(until: clock.now().addingTimeInterval(watch == nil ? Self.interval : Self.longestRest)) {
                    try? await clock.sleep(for: Self.pause)
                }
                withExtendedLifetime(watch) {}
            }
        }
    }
    /// Whether the new file is still the same after a while. Not cut short by a change: the rest of the app may still be copied while its
    /// program is already there.
    private func isSettled(_ found: FileAttributes) async -> Bool {
        try? await clock.sleep(for: Self.interval)
        return !Task.isCancelled && look() == found
    }
    private func look() -> FileAttributes? { try? fileSystem.attributes(executable) }

    public func stop() async { await loop.stop() }
}
